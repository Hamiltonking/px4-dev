# trajectory_tracking

把 ROS 2 发来的**一个目标点**变成**连续的轨迹设定点**，在 Offboard 模式下驱动多旋翼飞过去。

```text
ROS 2  /fmu/in/goto_setpoint        (px4_msgs/msg/GotoSetpoint)
  └─ uXRCE-DDS ─> uORB goto_setpoint
       └─ 本模块（50Hz）
            ├─ offboard_control_mode  10Hz  ← Offboard 模式的“心跳”
            └─ trajectory_setpoint    50Hz  ← 位置/速度/加速度/加加速度连续
                 └─ mc_pos_control ─> mc_att_control ─> ... ─> 电机
```

## 为什么输入用 `goto_setpoint`

- `GotoSetpoint` 的语义就是“目标点 + 速度约束”，头注释写着
  *Setpoints do not need to be kinematically consistent*；
- `TrajectorySetpoint` 是“给位置环的连续设定点”（要求运动学可行），
  而且正是本模块的**输出**，不能同时当输入；
- `goto_setpoint` 已由 `dds_topics.yaml` 桥接，且树内没有其它内部发布者。

## 行为

| 时机 | 动作 |
| --- | --- |
| 收到目标 | 记录目标；目标明显变化时重置平滑器 |
| 每 20ms | `PositionSmoothing` 从当前位置平滑逼近目标 → 发布 `trajectory_setpoint` |
| 每 100ms | 发布 `offboard_control_mode{position=true}` |
| 不在 Offboard | **不写** `trajectory_setpoint`（其它模式里这个话题归 PX4 内部） |
| 目标保持 | 收到后一直保持，直到新目标覆盖 / 退出 Offboard / `trajectory_tracking stop` |

## 踩过的坑：`PositionSmoothing` 的限制默认是 0

`VelocitySmoothing::_max_jerk{0.f}`，`PositionSmoothing` 的 `_cruise_speed` /
`_target_acceptance_radius` / `_horizontal_trajectory_gain` 也全是 `0.f`，没有兜底。
漏设 `setMaxJerk()` 会让 `computeXYSpeedFromWaypoints()` 除以 0，设定点变 NaN 并朝反方向漂移。
`GotoControl` 是靠 `MPC_*` 参数把它们设上的（见
`src/modules/mc_pos_control/MulticopterPositionControl.cpp:198-208`）。

## 与 `mc_pos_control` 的一行协同改动

`GotoControl` 也订阅 `goto_setpoint` 并写 `trajectory_setpoint`。
在 `MulticopterPositionControl.cpp` 的 `goto_setpoint_enable` 上加了
`&& !_vehicle_control_mode.flag_control_offboard_enabled`，
语义：**Offboard 下 `goto_setpoint` 归外部轨迹生成器所有**。

## 用法

```text
pxh> trajectory_tracking start|status|stop
```

**不会随机自启动**：SITL 的 `ROMFS/px4fmu_common/init.d-posix/rcS` 里没有它
（曾加过自启，已删除）。所以每次跑仿真要手动：

```text
pxh> trajectory_tracking start
pxh> trajectory_tracking status     # 期望 goal: none（起来了，还没收到目标）
```

> 顺序要求：**先 `start`，再发目标点**。uORB 的新订阅者从当前 generation 开始记账，
> 看不到订阅之前发布过的 `goto_setpoint`，所以模块起晚了会一直 `goal: none`，
> 发心跳也不会开始，外部切 Offboard 会被拒。
