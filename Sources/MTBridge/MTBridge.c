#include "MTBridge.h"

#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stddef.h>

typedef void *MTDeviceRef;
typedef CFTypeRef MTActuatorRef;
typedef int (*MTContactCallback)(MTDeviceRef, MTTouch *, int, double, int);

typedef CFMutableArrayRef (*MTDeviceCreateListFn)(void);
typedef void (*MTRegisterContactFrameCallbackFn)(MTDeviceRef, MTContactCallback);
typedef void (*MTUnregisterContactFrameCallbackFn)(MTDeviceRef, MTContactCallback);
typedef int (*MTDeviceStartFn)(MTDeviceRef, int);
typedef int (*MTDeviceStopFn)(MTDeviceRef);
typedef int (*MTDeviceGetDeviceIDFn)(MTDeviceRef, uint64_t *);
typedef MTActuatorRef (*MTDeviceGetMTActuatorFn)(MTDeviceRef);
typedef MTActuatorRef (*MTActuatorCreateFromDeviceIDFn)(uint64_t);
typedef int32_t (*MTActuatorOpenFn)(MTActuatorRef);
typedef int32_t (*MTActuatorCloseFn)(MTActuatorRef);
typedef bool (*MTActuatorIsOpenFn)(MTActuatorRef);
typedef int32_t (*MTActuatorActuateFn)(MTActuatorRef, int32_t, uint32_t, float, float);

static pthread_mutex_t gLock = PTHREAD_MUTEX_INITIALIZER;
static void *gHandle = NULL;
static MTDeviceCreateListFn gCreateList = NULL;
static MTRegisterContactFrameCallbackFn gRegister = NULL;
static MTUnregisterContactFrameCallbackFn gUnregister = NULL;
static MTDeviceStartFn gStart = NULL;
static MTDeviceStopFn gStop = NULL;
static MTDeviceGetDeviceIDFn gGetDeviceID = NULL;
static MTDeviceGetMTActuatorFn gDeviceGetActuator = NULL;
static MTActuatorCreateFromDeviceIDFn gActuatorCreateFromID = NULL;
static MTActuatorOpenFn gActuatorOpen = NULL;
static MTActuatorCloseFn gActuatorClose = NULL;
static MTActuatorIsOpenFn gActuatorIsOpen = NULL;
static MTActuatorActuateFn gActuatorActuate = NULL;

static CFArrayRef gDevices = NULL;
static MTActuatorRef gActuator = NULL;
static MTBTouchCallback gCallback = NULL;

static int contactCallback(MTDeviceRef device, MTTouch *touches, int count, double timestamp, int frame) {
    MTBTouchCallback cb = gCallback;
    if (cb) {
        cb(touches, count, timestamp, frame, (uintptr_t)device);
    }
    return 0;
}

static bool loadFrameworkLocked(void) {
    if (gHandle) return true;
    gHandle = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW);
    if (!gHandle) return false;
    gCreateList = (MTDeviceCreateListFn)dlsym(gHandle, "MTDeviceCreateList");
    gRegister = (MTRegisterContactFrameCallbackFn)dlsym(gHandle, "MTRegisterContactFrameCallback");
    gUnregister = (MTUnregisterContactFrameCallbackFn)dlsym(gHandle, "MTUnregisterContactFrameCallback");
    gStart = (MTDeviceStartFn)dlsym(gHandle, "MTDeviceStart");
    gStop = (MTDeviceStopFn)dlsym(gHandle, "MTDeviceStop");
    if (!gCreateList || !gRegister || !gStart || !gStop) {
        dlclose(gHandle);
        gHandle = NULL;
        return false;
    }
    // Опциональные символы актуатора Taptic Engine (если исчезнут в будущей macOS — просто сработает fallback).
    gGetDeviceID = (MTDeviceGetDeviceIDFn)dlsym(gHandle, "MTDeviceGetDeviceID");
    gDeviceGetActuator = (MTDeviceGetMTActuatorFn)dlsym(gHandle, "MTDeviceGetMTActuator");
    gActuatorCreateFromID = (MTActuatorCreateFromDeviceIDFn)dlsym(gHandle, "MTActuatorCreateFromDeviceID");
    gActuatorOpen = (MTActuatorOpenFn)dlsym(gHandle, "MTActuatorOpen");
    gActuatorClose = (MTActuatorCloseFn)dlsym(gHandle, "MTActuatorClose");
    gActuatorIsOpen = (MTActuatorIsOpenFn)dlsym(gHandle, "MTActuatorIsOpen");
    gActuatorActuate = (MTActuatorActuateFn)dlsym(gHandle, "MTActuatorActuate");
    return true;
}

static void releaseActuatorLocked(void) {
    if (gActuator) {
        CFRelease(gActuator);
        gActuator = NULL;
    }
}

static void resolveActuatorFromDevicesLocked(CFArrayRef devices) {
    releaseActuatorLocked();
    if (!devices || !gActuatorOpen || !gActuatorClose || !gActuatorActuate) return;
    CFIndex count = CFArrayGetCount(devices);
    for (CFIndex i = 0; i < count; i++) {
        MTDeviceRef device = (MTDeviceRef)CFArrayGetValueAtIndex(devices, i);
        if (gDeviceGetActuator) {
            MTActuatorRef act = gDeviceGetActuator(device);
            if (act) {
                gActuator = CFRetain(act);
                return;
            }
        }
        if (gGetDeviceID && gActuatorCreateFromID) {
            uint64_t devID = 0;
            if (gGetDeviceID(device, &devID) == 0 && devID != 0) {
                MTActuatorRef act = gActuatorCreateFromID(devID);
                if (act) {
                    gActuator = act;
                    return;
                }
            }
        }
    }
}

static void stopLocked(void) {
    releaseActuatorLocked();
    if (!gDevices) return;
    CFIndex count = CFArrayGetCount(gDevices);
    for (CFIndex i = 0; i < count; i++) {
        MTDeviceRef device = (MTDeviceRef)CFArrayGetValueAtIndex(gDevices, i);
        if (gUnregister) gUnregister(device, contactCallback);
        gStop(device);
    }
    CFRelease(gDevices);
    gDevices = NULL;
}

void MTBStop(void) {
    pthread_mutex_lock(&gLock);
    stopLocked();
    pthread_mutex_unlock(&gLock);
}

int MTBStart(MTBTouchCallback callback) {
    pthread_mutex_lock(&gLock);
    if (!loadFrameworkLocked()) {
        pthread_mutex_unlock(&gLock);
        return -1;
    }
    stopLocked();
    gCallback = callback;
    gDevices = gCreateList();
    if (!gDevices) {
        pthread_mutex_unlock(&gLock);
        return 0;
    }
    CFIndex count = CFArrayGetCount(gDevices);
    for (CFIndex i = 0; i < count; i++) {
        MTDeviceRef device = (MTDeviceRef)CFArrayGetValueAtIndex(gDevices, i);
        gRegister(device, contactCallback);
        gStart(device, 0);
    }
    resolveActuatorFromDevicesLocked(gDevices);
    pthread_mutex_unlock(&gLock);
    return (int)count;
}

bool MTBHasActuator(void) {
    pthread_mutex_lock(&gLock);
    bool has = (gActuator != NULL && gActuatorOpen != NULL && gActuatorClose != NULL && gActuatorActuate != NULL);
    pthread_mutex_unlock(&gLock);
    return has;
}

int32_t MTBActuate(int32_t actuationID, uint32_t flags, float intensity, float timeScale) {
    pthread_mutex_lock(&gLock);
    if (!gActuator || !gActuatorOpen || !gActuatorClose || !gActuatorActuate) {
        pthread_mutex_unlock(&gLock);
        return -1;
    }

    bool wasOpen = gActuatorIsOpen ? gActuatorIsOpen(gActuator) : false;
    if (!wasOpen) {
        int32_t openRes = gActuatorOpen(gActuator);
        if (openRes != 0) {
            pthread_mutex_unlock(&gLock);
            return openRes;
        }
    }

    int32_t res = gActuatorActuate(gActuator, actuationID, flags, intensity, timeScale);

    // Обязательно закрываем, если открывали сами, чтобы никогда не блокировать WindowServer.
    if (!wasOpen) {
        gActuatorClose(gActuator);
    }
    pthread_mutex_unlock(&gLock);
    return res;
}
