# 方式一：固定周期调度 ScheduleOnInterval()
例如：
```cpp
MyController::MyController() :
    ModuleParams(nullptr),
    ScheduledWorkItem(
        MODULE_NAME,
        px4::wq_configurations::nav_and_controllers
    )
{
}

bool MyController::init()
{
    ScheduleOnInterval(10_ms);
    return true;
}

```



这里：`ScheduleOnInterval(10_ms);`


表示每隔 10 ms 调度一次 Run()。


# 方式二：uORB 回调调度 registerCallback()
这种方式在 PX4 中也非常常见。

例如：
```cpp
uORB::Subscription _att_sub{
    ORB_ID(vehicle_attitude)
};


初始化：
bool MyController::init()
{
    if (!_att_sub.registerCallback()) {
        return false;
    }

    return true;
}
```



这段代码的含义是：

当 `vehicle_attitude` 这个 Topic 更新时，通知 Work Queue 调度你的工作项。

# 方式三：手动调度 ScheduleNow()
你也可以在 Run() 中主动安排下一次运行。
```cpp
void MyController::Run()
{
    PX4_INFO("Run called");

    ScheduleNow();
}
//这个相当于尽可能快的调用，会很快占满内存
```


这里：`ScheduleNow();`


表示立即请求再次调度。
