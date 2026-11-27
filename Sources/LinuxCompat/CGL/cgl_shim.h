// OpenGL 3.3+ core profile and EGL for the Linux renderer (MolRender/GL).
// libOpenGL (glvnd) exports every core entry point, so prototypes are declared directly; the same calls work
// in GTK's GtkGLArea context and in the renderer's own offscreen EGL context.
#ifndef VIBEVIEW_CGL_SHIM_H
#define VIBEVIEW_CGL_SHIM_H
#define GL_GLEXT_PROTOTYPES 1
#include <GL/glcorearb.h>
#include <EGL/egl.h>
#include <EGL/eglext.h>
#endif
