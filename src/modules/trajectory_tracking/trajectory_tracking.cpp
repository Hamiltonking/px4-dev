/****************************************************************************
 *
 *   trajectory_tracking
 *
 ****************************************************************************/

#include "trajectory_tracking.hpp"

#include <mathlib/mathlib.h>

using namespace time_literals;
using namespace matrix;

ModuleBase::Descriptor trajectory_tracking::desc{task_spawn, custom_command, print_usage};

trajectory_tracking::trajectory_tracking() :
	ModuleParams(nullptr),
	ScheduledWorkItem(MODULE_NAME, px4::wq_configurations::nav_and_controllers)
{
}

trajectory_tracking::~trajectory_tracking()
{
	perf_free(_cycle_perf);
}

bool trajectory_tracking::init()
{
	// 以固定 50Hz 跑在 nav_and_controllers 队列上（和 mc_pos_control 同一个队列，
	// 避免跨队列的调度抖动）
	ScheduleOnInterval(kLoopInterval);

	return true;
}

void trajectory_tracking::Run()
{
	if (should_exit()) {
		ScheduleClear();
		exit_and_cleanup(desc);
		return;
	}

	perf_begin(_cycle_perf);

	pollGoal();

	if (_have_goal) {
		generateAndPublish();

	} else {
		_last_run = 0;
	}

	perf_end(_cycle_perf);
}

void trajectory_tracking::pollGoal()
{
	// goto_setpoint 是“目标”语义：收到一个就一直跟着，直到有新目标覆盖。
	// （这也是它和 trajectory_setpoint 的区别——后者是必须连续刷新的设定点流。）
	goto_setpoint_s setpoint;

	while (_goto_setpoint_sub.update(&setpoint)) {

		const Vector3f target{setpoint.position};

		if (!target.isAllFinite()) {
			PX4_WARN("ignored goto_setpoint: position is not finite");
			continue;
		}

		const bool has_yaw = setpoint.flag_control_heading && PX4_ISFINITE(setpoint.heading);

		float max_horizontal_speed = kDefaultMaxHorizontalSpeed;

		if (setpoint.flag_set_max_horizontal_speed && PX4_ISFINITE(setpoint.max_horizontal_speed)) {
			// 外部只能要求“更慢”，不能要求比默认更快
			max_horizontal_speed = math::constrain(setpoint.max_horizontal_speed, 0.f, kDefaultMaxHorizontalSpeed);
		}

		float max_vertical_speed = kDefaultMaxVerticalSpeed;

		if (setpoint.flag_set_max_vertical_speed && PX4_ISFINITE(setpoint.max_vertical_speed)) {
			max_vertical_speed = math::constrain(setpoint.max_vertical_speed, 0.f, kDefaultMaxVerticalSpeed);
		}

		float max_heading_rate = kMaxHeadingRate;

		if (setpoint.flag_set_max_heading_rate && PX4_ISFINITE(setpoint.max_heading_rate)) {
			max_heading_rate = math::constrain(setpoint.max_heading_rate, 0.f, kMaxHeadingRate);
		}

		// 首次收到目标、目标点明显变化、或朝向控制开关变化 -> 重置平滑器
		const bool goal_changed = !_have_goal
					  || (target - _target_position).norm() > kGoalChangeThreshold
					  || (has_yaw != _target_has_yaw)
					  || (has_yaw && fabsf(matrix::wrap_pi(setpoint.heading - _target_yaw)) > math::radians(1.f));

		if (goal_changed) {
			_reset_requested = true;
			PX4_INFO("new goal: x=%.2f y=%.2f z=%.2f (NED, m), yaw=%s, max_speed=%.2f m/s",
				 (double)target(0), (double)target(1), (double)target(2),
				 has_yaw ? "controlled" : "not controlled", (double)max_horizontal_speed);
		}

		_target_position = target;
		_target_yaw = has_yaw ? matrix::wrap_pi(setpoint.heading) : NAN;
		_target_has_yaw = has_yaw;
		_max_horizontal_speed = max_horizontal_speed;
		_max_vertical_speed = max_vertical_speed;
		_max_heading_rate = max_heading_rate;
		_have_goal = true;
	}
}

bool trajectory_tracking::resetSmoothersToCurrentState(const vehicle_local_position_s &local_pos)
{
	const Vector3f position{local_pos.x, local_pos.y, local_pos.z};
	Vector3f velocity{};

	if (local_pos.v_xy_valid && local_pos.v_z_valid) {
		velocity = Vector3f{local_pos.vx, local_pos.vy, local_pos.vz};
	}

	Vector3f acceleration{};

	if (PX4_ISFINITE(local_pos.ax) && PX4_ISFINITE(local_pos.ay) && PX4_ISFINITE(local_pos.az)) {
		acceleration = Vector3f{local_pos.ax, local_pos.ay, local_pos.az};
	}

	if (!position.isAllFinite() || !velocity.isAllFinite() || !acceleration.isAllFinite()) {
		return false;
	}

	_position_smoothing.reset(acceleration, velocity, position);

	if (PX4_ISFINITE(local_pos.heading)) {
		_heading_smoothing.reset(local_pos.heading, 0.f);
	}

	return true;
}

void trajectory_tracking::generateAndPublish()
{
	// --- offboard 心跳 ---
	// PX4 只根据 offboard_control_mode 判断“外部控制源还在不在”，
	// 所以只要还有目标，就以 10Hz 续命。
	if (hrt_elapsed_time(&_last_offboard_publish) >= kOffboardHeartbeatInterval) {
		offboard_control_mode_s offboard_control_mode{};
		offboard_control_mode.position = true;  // 位置控制（NED），其余全 false
		offboard_control_mode.timestamp = hrt_absolute_time();
		_offboard_control_mode_pub.publish(offboard_control_mode);
		_last_offboard_publish = offboard_control_mode.timestamp;
	}

	vehicle_local_position_s local_pos;

	if (!_local_pos_sub.copy(&local_pos) || !local_pos.xy_valid || !local_pos.z_valid) {
		return;
	}

	const Vector3f position{local_pos.x, local_pos.y, local_pos.z};

	if (!position.isAllFinite()) {
		return;
	}

	const hrt_abstime now = hrt_absolute_time();

	const float dt = (_last_run == 0)
			 ? kLoopInterval * 1e-6f
			 : math::constrain((now - _last_run) * 1e-6f, 0.002f, 0.1f);

	_last_run = now;

	_vehicle_control_mode_sub.copy(&_vehicle_control_mode);

	const bool offboard = _vehicle_control_mode.flag_control_offboard_enabled
			      && _vehicle_control_mode.flag_multicopter_position_control_enabled;

	// 刚切进 Offboard 的那一帧，从无人机当前状态重新起步
	if (offboard && !_was_offboard) {
		_reset_requested = true;
	}

	_was_offboard = offboard;

	if (!offboard) {
		// 只在 Offboard 下写 trajectory_setpoint。
		// 其它模式里这个 topic 归 PX4 内部（position/goto 等）所有，
		// 外部写入会让飞行器在 position 模式下也去追我们的目标点，
		// 这正是 flight_modes/offboard.md 里警告的“指令冲突”。
		return;
	}

	if (_reset_requested) {
		if (!resetSmoothersToCurrentState(local_pos)) {
			PX4_WARN("cannot reset trajectory smoothers, local position not finite");
			return;
		}

		_reset_requested = false;
	}

	// --- 运动学限制 ---
	// 注意：PositionSmoothing 内部各限制默认是 0（尤其 max_jerk），必须显式设置，
	// 否则轨迹生成会除以 0 得到 NaN/发散。这里对齐 mc_pos_control 里 GotoControl
	// 从 MPC_* 参数取的那几个值。
	_position_smoothing.setCruiseSpeed(_max_horizontal_speed);
	_position_smoothing.setMaxVelocityXY(kMaxHorizontalSpeedLimit);
	_position_smoothing.setMaxAccelerationXY(kMaxHorizontalAcceleration);
	_position_smoothing.setMaxJerk(kMaxJerk);
	_position_smoothing.setMaxAllowedHorizontalError(kMaxHorizontalError);
	_position_smoothing.setMaxVelocityZ(_max_vertical_speed);
	_position_smoothing.setMaxAccelerationZ(kMaxVerticalAcceleration);

	// --- 生成平滑的轨迹设定点 ---
	PositionSmoothing::PositionSmoothingSetpoints setpoints;
	_position_smoothing.generateSetpoints(position, _target_position, Vector3f{}, dt, false, setpoints);

	trajectory_setpoint_s trajectory_setpoint{};
	setpoints.position.copyTo(trajectory_setpoint.position);
	setpoints.velocity.copyTo(trajectory_setpoint.velocity);
	setpoints.acceleration.copyTo(trajectory_setpoint.acceleration);
	setpoints.jerk.copyTo(trajectory_setpoint.jerk);

	if (_target_has_yaw) {
		_heading_smoothing.setMaxHeadingRate(_max_heading_rate);
		_heading_smoothing.setMaxHeadingAccel(kMaxHeadingAcceleration);
		_heading_smoothing.update(_target_yaw, dt);

		trajectory_setpoint.yaw = _heading_smoothing.getSmoothedHeading();
		trajectory_setpoint.yawspeed = _heading_smoothing.getSmoothedHeadingRate();

	} else {
		// NaN = 不控制朝向（mc_pos_control 会保持当前朝向）
		trajectory_setpoint.yaw = NAN;
		trajectory_setpoint.yawspeed = NAN;
	}

	trajectory_setpoint.timestamp = now;
	_trajectory_setpoint_pub.publish(trajectory_setpoint);
}

int trajectory_tracking::task_spawn(int argc, char *argv[])
{
	trajectory_tracking *instance = new trajectory_tracking();

	if (instance) {
		desc.object.store(instance);
		desc.task_id = task_id_is_work_queue;

		if (instance->init()) {
			return PX4_OK;
		}

	} else {
		PX4_ERR("alloc failed");
	}

	delete instance;
	desc.object.store(nullptr);
	desc.task_id = -1;

	return PX4_ERROR;
}

int trajectory_tracking::custom_command(int argc, char *argv[])
{
	return print_usage("unknown command");
}

int trajectory_tracking::print_status()
{
	PX4_INFO("goal: %s", _have_goal ? "received" : "none");

	if (_have_goal) {
		PX4_INFO("target: x=%.2f y=%.2f z=%.2f (NED, m), yaw=%s, max_speed=%.2f m/s",
			 (double)_target_position(0), (double)_target_position(1), (double)_target_position(2),
			 _target_has_yaw ? "controlled" : "not controlled",
			 (double)_max_horizontal_speed);

		vehicle_local_position_s local_pos;

		if (_local_pos_sub.copy(&local_pos) && PX4_ISFINITE(local_pos.x)) {
			const Vector3f current{local_pos.x, local_pos.y, local_pos.z};
			PX4_INFO("current: x=%.2f y=%.2f z=%.2f, distance to target: %.2f m",
				 (double)current(0), (double)current(1), (double)current(2),
				 (double)(current - _target_position).norm());
		}

		PX4_INFO("offboard: %s",
			 _vehicle_control_mode.flag_control_offboard_enabled ? "running" : "not in offboard mode");
	}

	perf_print_counter(_cycle_perf);

	return 0;
}

int trajectory_tracking::print_usage(const char *reason)
{
	if (reason) {
		PX4_WARN("%s\n", reason);
	}

	PRINT_MODULE_DESCRIPTION(
		R"DESCR_STR(
### Description

把 ROS 2 发来的一个目标点（uORB topic `goto_setpoint`）变成连续的
`trajectory_setpoint`，并在 Offboard 模式下驱动多旋翼飞过去。

模块内部用 PositionSmoothing / HeadingSmoothing 生成加加速度连续的轨迹，
同时以 10Hz 发布 `offboard_control_mode` 作为 Offboard 模式的心跳。

目标会一直保持，直到收到新目标 / 退出 Offboard 模式 / 停止本模块。

### Examples

trajectory_tracking start
trajectory_tracking status
trajectory_tracking stop
)DESCR_STR");

	PRINT_MODULE_USAGE_NAME("trajectory_tracking", "controller");
	PRINT_MODULE_USAGE_COMMAND("start");
	PRINT_MODULE_USAGE_DEFAULT_COMMANDS();

	return 0;
}

extern "C" __EXPORT int trajectory_tracking_main(int argc, char *argv[])
{
	return ModuleBase::main(trajectory_tracking::desc, argc, argv);
}
