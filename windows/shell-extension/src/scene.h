// What is drawn: spheres, sticks and the ribbon of proteins and nucleic acids, in the look of VibeView's own view
// (ball radius a quarter of the van der Waals radius, sticks of 0.12 angstrom, element and chain colours).
#pragma once
#include "model.h"

namespace vv {

struct Ball { Vec p; float r; uint32_t colour; };
struct Stick { Vec a, b; float r; uint32_t colour; };
struct Vertex { Vec p, n; uint32_t colour; };

struct Rotation {                                    // rows: the view's right, up and towards the viewer
    Vec x{1, 0, 0}, y{0, 1, 0}, z{0, 0, 1};
    Vec apply(Vec v) const { return {dot(x, v), dot(y, v), dot(z, v)}; }
    void turn(float right, float up);                // radians, about the view's own axes
};

struct Scene {
    std::vector<Ball> balls;
    std::vector<Stick> sticks;                       // every bond as one stick
    std::vector<Stick> lines;                        // double and triple bonds as two and three thin ones
    std::vector<Stick> edges;                        // of the unit cell
    std::vector<Vertex> vertices;
    std::vector<uint32_t> triangles;
    Vec centre;
    float radius = 1;                                // of a sphere around everything
    Rotation view;                                   // the widest side across the picture
    bool ribbon = false;
};

/// Perceives what the file leaves out (bonds, helices) and builds the scene. `detail` 0...2: how finely the ribbon is made.
bool buildScene(Molecule& mol, Scene& scene, int detail, const Deadline& deadline);

struct Picture {
    int width = 0, height = 0;
    std::vector<uint32_t> pixels;                    // BGRA from the top row down, not premultiplied
};

struct RenderOptions {
    int width = 256, height = 256;                   // at most this big
    bool crop = false;                               // cut to the molecule (thumbnails)
    int samples = 3;                                 // per pixel and direction
    float zoom = 1;
    bool occlusion = true;
};
bool render(const Scene& scene, const Rotation& view, const RenderOptions& options, Picture& out, const Deadline& deadline);

}  // namespace vv
