#ifndef FOLIO_WINDOW_TOOLS_H_
#define FOLIO_WINDOW_TOOLS_H_

#include <flutter/binary_messenger.h>

// Canale "folio/windows": trova la finestra della videochiamata (Meet, Zoom,
// Teams, Webex…), mette Folio e la chiamata affiancate, tiene Folio in primo
// piano e cattura l'immagine della finestra della chiamata (la slide).
void RegisterWindowTools(flutter::BinaryMessenger* messenger);

#endif
