#if __APPLE__
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#include <stdlib.h>
#include <string.h>
#include "TestHostPolicy.h"

static BOOL (*originalSetter)(id, SEL, NSApplicationActivationPolicy);
static bool installed;

bool TestHostPolicyIsInstalled(void) {
    return installed;
}

long TestHostPolicyActivationPolicy(long requested, const char *allowDockUI) {
    if (requested == NSApplicationActivationPolicyRegular &&
        !(allowDockUI && strcmp(allowDockUI, "1") == 0)) {
        return NSApplicationActivationPolicyAccessory;
    }
    return requested;
}

static BOOL setTestHostActivationPolicy(id application, SEL selector, NSApplicationActivationPolicy policy) {
    return originalSetter(application, selector,
                          TestHostPolicyActivationPolicy(policy, getenv("AGENTBAR_ALLOW_DOCK_TEST_UI")));
}

// Runs when either test runner loads the bundle, before any test body can promote its host.
// Native UI proofs need AGENTBAR_ALLOW_DOCK_TEST_UI=1 to preserve regular activation/window behavior.
__attribute__((constructor))
static void installTestHostPolicy(void) {
    Method method = class_getInstanceMethod(objc_getClass("NSApplication"), @selector(setActivationPolicy:));
    if (method) {
        originalSetter = (BOOL (*)(id, SEL, NSApplicationActivationPolicy))(IMP)
            method_setImplementation(method, (IMP)setTestHostActivationPolicy);
        installed = originalSetter != NULL;
    }
}
#endif
