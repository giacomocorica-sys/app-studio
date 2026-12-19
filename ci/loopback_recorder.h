#ifndef FOLIO_LOOPBACK_RECORDER_H_
#define FOLIO_LOOPBACK_RECORDER_H_

#include <flutter/binary_messenger.h>

// Canale "folio/loopback": registra l'audio che esce dal PC (qualsiasi app:
// Zoom, Meet, Teams, browser...) ed eventualmente il microfono, in due file
// WAV a 16 kHz mono che Dart poi unisce.
void RegisterLoopbackRecorder(flutter::BinaryMessenger* messenger);

#endif
