// Implementations of the vendored stb single-file libraries (public domain / MIT,
// https://github.com/nothings/stb): PNG/JPEG decoding and JPEG/PNG encoding only.
// Local change: stb_image_write never subsamples JPEG chroma (search "appitool-marketing").
#define STBI_ONLY_PNG
#define STBI_ONLY_JPEG
#define STBI_NO_STDIO
#define STB_IMAGE_IMPLEMENTATION
#include "stb_image.h"

#define STBI_WRITE_NO_STDIO
#define STB_IMAGE_WRITE_IMPLEMENTATION
#include "stb_image_write.h"
