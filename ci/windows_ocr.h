#ifndef FOLIO_WINDOWS_OCR_H_
#define FOLIO_WINDOWS_OCR_H_

#include <flutter/binary_messenger.h>

// Canale "folio/ocr": testo da immagini (Windows.Media.Ocr) e
// riconoscimento della scrittura a mano (Windows Ink Analysis), offline.
void RegisterWindowsOcr(flutter::BinaryMessenger* messenger);

#endif
