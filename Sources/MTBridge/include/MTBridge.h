#ifndef MTBRIDGE_H
#define MTBRIDGE_H

#include <stdint.h>
#include <stdbool.h>

// Раскладка структур приватного MultitouchSupport.framework.
typedef struct {
    float x;
    float y;
} MTPoint;

typedef struct {
    MTPoint position;
    MTPoint velocity;
} MTVector;

// Стадии касания (поле stage).
enum {
    MTTouchStageNotTracking = 0,
    MTTouchStageStartInRange = 1,
    MTTouchStageHoverInRange = 2,
    MTTouchStageMakeTouch = 3,
    MTTouchStageTouching = 4,
    MTTouchStageBreakTouch = 5,
    MTTouchStageLingerInRange = 6,
    MTTouchStageOutOfRange = 7,
};

typedef struct {
    int32_t frame;
    double timestamp;
    int32_t pathIndex;   // уникальный id касания на время его жизни
    int32_t stage;
    int32_t fingerID;
    int32_t handID;
    MTVector normalized; // 0...1, начало координат в левом нижнем углу
    float zTotal;
    int32_t field9;
    float angle;
    float majorAxis;
    float minorAxis;
    MTVector absolute;
    int32_t field14;
    int32_t field15;
    float zDensity;
} MTTouch;

typedef void (*MTBTouchCallback)(const MTTouch *touches, int count, double timestamp, int frame, uintptr_t device);

/// Запускает все мультитач-устройства. Возвращает число устройств или -1, если фреймворк не загрузился.
int MTBStart(MTBTouchCallback callback);

/// Останавливает устройства (нужно, например, перед перезапуском после сна).
void MTBStop(void);

/// Проверяет, доступен ли аппаратный MTActuator трекпада (Taptic Engine).
bool MTBHasActuator(void);

/// Воспроизводит тактильный импульс через MTActuatorActuate.
/// Возвращает 0 при успехе, -1 если актуатор недоступен, иначе код IOReturn.
int32_t MTBActuate(int32_t actuationID, uint32_t flags, float intensity, float timeScale);

#endif
