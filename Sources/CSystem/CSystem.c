#include "CSystem.h"
#include <dlfcn.h>
#include <string.h>

#define LOOKUP(type, name) \
    static type function; \
    static dispatch_once_t once; \
    dispatch_once(&once, ^{ function = (type)dlsym(RTLD_DEFAULT, name); })

bool TrioEnterSandbox(void) {
    typedef int (*Function)(const char *, uint64_t, char **);
    LOOKUP(Function, "sandbox_init");
    if (!function) return false;
    const char *profile =
        "(version 1)"
        "(allow default)"
        "(deny network*)"
        "(deny process-exec*)"
        "(deny process-fork)";
    char *error = NULL;
    return function(profile, 0, &error) == 0;
}

CGWindowID TrioWindowID(AXUIElementRef element) {
    typedef AXError (*Function)(AXUIElementRef, CGWindowID *);
    LOOKUP(Function, "_AXUIElementGetWindow");
    CGWindowID windowID = kCGNullWindowID;
    if (!function || function(element, &windowID) != kAXErrorSuccess) return kCGNullWindowID;
    return windowID;
}

AXUIElementRef TrioCreateElement(pid_t pid, uint64_t elementID) {
    typedef AXUIElementRef (*Function)(CFDataRef);
    LOOKUP(Function, "_AXUIElementCreateWithRemoteToken");
    if (!function) return NULL;
    uint8_t token[20] = {0};
    uint32_t magic = 0x636f636f;
    memcpy(token, &pid, sizeof(pid));
    memcpy(token + 8, &magic, sizeof(magic));
    memcpy(token + 12, &elementID, sizeof(elementID));
    CFDataRef data = CFDataCreate(NULL, token, sizeof(token));
    AXUIElementRef element = function(data);
    CFRelease(data);
    return element;
}

static int ConnectionID(void) {
    typedef int (*Function)(void);
    LOOKUP(Function, "CGSMainConnectionID");
    return function ? function() : 0;
}

CFArrayRef TrioCopySpaces(CGWindowID windowID) {
    typedef CFArrayRef (*Function)(int, int, CFArrayRef);
    LOOKUP(Function, "CGSCopySpacesForWindows");
    int connection = ConnectionID();
    if (!function || !connection) return NULL;
    CFNumberRef number = CFNumberCreate(NULL, kCFNumberSInt32Type, &windowID);
    CFArrayRef windows = CFArrayCreate(NULL, (const void **)&number, 1, &kCFTypeArrayCallBacks);
    CFArrayRef spaces = function(connection, 7, windows);
    CFRelease(windows);
    CFRelease(number);
    return spaces;
}

CFArrayRef TrioCopyManagedDisplaySpaces(void) {
    typedef CFArrayRef (*Function)(int);
    LOOKUP(Function, "CGSCopyManagedDisplaySpaces");
    int connection = ConnectionID();
    return function && connection ? function(connection) : NULL;
}

bool TrioFocusWindow(pid_t pid, CGWindowID windowID) {
    typedef OSStatus (*ProcessFunction)(pid_t, ProcessSerialNumber *);
    typedef CGError (*FrontFunction)(ProcessSerialNumber *, CGWindowID, uint32_t);
    typedef CGError (*EventFunction)(ProcessSerialNumber *, uint8_t *);
    static ProcessFunction processForPID;
    static FrontFunction setFront;
    static EventFunction postEvent;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        processForPID = (ProcessFunction)dlsym(RTLD_DEFAULT, "GetProcessForPID");
        setFront = (FrontFunction)dlsym(RTLD_DEFAULT, "_SLPSSetFrontProcessWithOptions");
        postEvent = (EventFunction)dlsym(RTLD_DEFAULT, "SLPSPostEventRecordTo");
    });
    if (!processForPID || !setFront || !postEvent) return false;
    ProcessSerialNumber process = {0, 0};
    if (processForPID(pid, &process) != noErr) return false;
    if (setFront(&process, windowID, 0x200) != kCGErrorSuccess) return false;
    uint8_t record[0xf8] = {0};
    record[0x04] = 0xf8;
    record[0x3a] = 0x10;
    memcpy(record + 0x3c, &windowID, sizeof(windowID));
    memset(record + 0x20, 0xff, 0x10);
    record[0x08] = 0x01;
    postEvent(&process, record);
    record[0x08] = 0x02;
    postEvent(&process, record);
    return true;
}
