#ifndef CSYSTEM_H
#define CSYSTEM_H

#include <ApplicationServices/ApplicationServices.h>
#include <stdbool.h>

CF_ASSUME_NONNULL_BEGIN

bool TrioEnterSandbox(void);
CGWindowID TrioWindowID(AXUIElementRef element);
AXUIElementRef _Nullable TrioCreateElement(pid_t pid, uint64_t elementID) CF_RETURNS_RETAINED;
CFArrayRef _Nullable TrioCopySpaces(CGWindowID windowID) CF_RETURNS_RETAINED;
CFArrayRef _Nullable TrioCopyManagedDisplaySpaces(void) CF_RETURNS_RETAINED;
bool TrioFocusWindow(pid_t pid, CGWindowID windowID);

CF_ASSUME_NONNULL_END

#endif
