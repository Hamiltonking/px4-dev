include(px4_add_library)

px4_add_module(
	MODULE modules__trajectory_tracking
	MAIN trajectory_tracking
	STACK_MAIN 4096
	SRCS
		trajectory_tracking.c
		trajectory_tracking.hpp
	DEPENDS
		px4_work_queue
	)
