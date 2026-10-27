#pragma once

#if __APPLE__
#include <stdbool.h>

bool TestHostPolicyIsInstalled(void);
long TestHostPolicyActivationPolicy(long requested, const char *allowDockUI);
#endif
