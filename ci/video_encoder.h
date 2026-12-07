#ifndef FOLIO_VIDEO_ENCODER_H_
#define FOLIO_VIDEO_ENCODER_H_

#include <flutter/binary_messenger.h>

// Canale "folio/video": crea un MP4 (H.264 + AAC) con Media Foundation.
void RegisterVideoEncoder(flutter::BinaryMessenger* messenger);

#endif
