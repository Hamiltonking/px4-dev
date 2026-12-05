/****************************************************************************
 *
 *   trajectory_tracking —— 把“一个目标点”变成“连续、平滑的轨迹设定点”
 *
 *   链路：
 *     ROS 2 (/fmu/in/goto_setpoint) -> uXRCE-DDS -> uORB goto_setpoint
 *       -> 本模块 -> trajectory_setpoint -> mc_pos_control -> ... -> 电机
 *
 *   为什么输入用 GotoSetpoint：
 *     - 它本来就是“目标点 + 速度约束”的语义，头文件明确写
 *       "Setpoints do not need to be kinematically consistent"，
 *       正是给“上层随便丢一个目标过来”的场景准备的；
 *     - 它已经在 dds_topics.yaml 里桥接（/fmu/in/goto_setpoint），
 *       而且本树里没有任何内部模块发布它，就是留给外部用的；
 *     - 相比之下 TrajectorySetpoint 是“给位置环的连续设定点”，
 *       要求运动学可行，而且正好是本模块的输出，不能同时当输入。
 *
 *   Offboard 的约定（见 docs/en/flight_modes/offboard.md）：
 *     1. 周期性地发 offboard_control_mode 作为“心跳”，否则 COM_OF_LOSS_T 后触发 failsafe；
 *     2. trajectory_setpoint 只在 Offboard 模式下写，其它模式里这个 topic 归 PX4 内部所有。
 *
 ****************************************************************************/

#pragma once

#include <drivers/drv_hrt.h>
#include <lib/motion_planning/HeadingSmoothing.hpp>
#include <lib/motion_planning/PositionSmoothing.hpp>
#include <lib/perf/perf_counter.h>
#include <matrix/math.hpp>
#include <px4_platform_common/defines.h>
#include <px4_platform_common/module.h>
#include <px4_platform_common/module_params.h>
#include <px4_platform_common/px4_work_queue/ScheduledWorkItem.hpp>
#include <uORB/Publication.hpp>
#include <uORB/Subscription.hpp>
#include <uORB/topics/goto_setpoint.h>
#include <uORB/topics/offboard_control_mode.h>
#include <uORB/topics/trajectory_setpoint.h>
#include <uORB/topics/vehicle_control_mode.h>
#include <uORB/topics/vehicle_local_position.h>

using namespace time_literals;

class trajectory_tracking : public ModuleBase, public ModuleParams, public px4::ScheduledWorkItem
{
public:
	static Descriptor desc;

	trajectory_tracking();
	~trajectory_tracking() override;

	/** @see ModuleBase */
	static int task_spawn(int argc, char *argv[]);

	/** @see ModuleBase */
	static int custom_command(int argc, char *argv[]);

	/** @see ModuleBase */
	static int print_usage(const char *reason = nullptr);

	bool init();

	/** @see ModuleBase::print_status() */
	int print_status() override;

private:
	void Run() override;

	/** 读取新到的目标点，必要时标记重置平滑器 */
	void pollGoal();

	/** 发布 offboard 心跳，并生成/发布 trajectory_setpoint */
	void generateAndPublish();

	/** 用当前位置/速度/朝向初始化平滑器，保证目标切换时不跳变 */
	bool resetSmoothersToCurrentState(const vehicle_local_position_s &local_pos);

	// 轨迹生成周期：50Hz。mc_pos_control 每个周期取最新值，50Hz 足够平滑。
	static constexpr uint32_t kLoopInterval{20_ms};

	// offboard 心跳周期：10Hz。PX4 默认 COM_OF_LOSS_T=0.5s，10Hz 有 5 倍余量。
	static constexpr uint32_t kOffboardHeartbeatInterval{100_ms};

	// 默认运动学限制（目标消息里的约束只能比它更保守，不能更激进）
	static constexpr float kDefaultMaxHorizontalSpeed{3.f};  // [m/s]  巡航速度
	static constexpr float kMaxHorizontalSpeedLimit{12.f};   // [m/s]  MPC_XY_VEL_MAX
	static constexpr float kMaxHorizontalAcceleration{2.f};  // [m/s^2] MPC_ACC_HOR
	static constexpr float kMaxJerk{4.f};                    // [m/s^3] MPC_JERK_AUTO
	static constexpr float kMaxHorizontalError{2.f};         // [m]     MPC_XY_ERR_MAX
	static constexpr float kDefaultMaxVerticalSpeed{1.5f};   // [m/s]   MPC_Z_V_AUTO_UP/DN
	static constexpr float kMaxVerticalAcceleration{1.f};    // [m/s^2] MPC_ACC_UP/DOWN_MAX
	static constexpr float kMaxHeadingRate{1.f};             // [rad/s]
	static constexpr float kMaxHeadingAcceleration{2.f};     // [rad/s^2]

	// 目标点位移超过这个值才认为换了一个新目标（避免浮点抖动导致反复重置）
	static constexpr float kGoalChangeThreshold{0.05f};  // [m]

	// 收到第一个目标之后一直保持，直到有新目标覆盖 / 退出 Offboard / 停止模块
	bool _have_goal{false};
	matrix::Vector3f _target_position{};
	float _target_yaw{NAN};
	bool _target_has_yaw{false};
	float _max_horizontal_speed{kDefaultMaxHorizontalSpeed};
	float _max_vertical_speed{kDefaultMaxVerticalSpeed};
	float _max_heading_rate{kMaxHeadingRate};

	// 需要在下一次生成轨迹前，用无人机当前状态重新初始化平滑器
	bool _reset_requested{false};
	// 上一帧是否处于 Offboard（用于检测“刚切进 Offboard”的那一帧）
	bool _was_offboard{false};

	hrt_abstime _last_run{0};
	hrt_abstime _last_offboard_publish{0};

	PositionSmoothing _position_smoothing{};
	HeadingSmoothing _heading_smoothing{};

	uORB::Subscription _goto_setpoint_sub{ORB_ID(goto_setpoint)};
	uORB::Subscription _local_pos_sub{ORB_ID(vehicle_local_position)};
	uORB::Subscription _vehicle_control_mode_sub{ORB_ID(vehicle_control_mode)};

	uORB::Publication<trajectory_setpoint_s> _trajectory_setpoint_pub{ORB_ID(trajectory_setpoint)};
	uORB::Publication<offboard_control_mode_s> _offboard_control_mode_pub{ORB_ID(offboard_control_mode)};

	perf_counter_t _cycle_perf{perf_alloc(PC_ELAPSED, MODULE_NAME": cycle time")};

	vehicle_control_mode_s _vehicle_control_mode{};
};
