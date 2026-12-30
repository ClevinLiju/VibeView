#ifndef VV_CINCHI_H
#define VV_CINCHI_H

/* A flat door to the IUPAC InChI library (../inchi, unmodified): plain arrays in, copies out. The library keeps some
   state in static variables, so the caller must make one call at a time (InChI.swift holds a lock). */

typedef struct {
    char symbol[6];
    int charge;
    int radical;      /* 0 none, 1 singlet, 2 doublet, 3 triplet */
    int isotope;      /* mass number, 0 = natural */
    int hydrogens;    /* implicit H without a stated isotope */
    int protium, deuterium, tritium;   /* implicit H with one */
    double x, y, z;
} vv_inchi_atom;

/* neighbors as in inchi_api.h: a missing fourth neighbour (H or lone pair) is the central atom itself. */
typedef struct {
    int type;         /* 1 double bond, 2 tetrahedral, 3 allene */
    int parity;       /* 1 odd, 2 even; 3 unknown, 4 undefined */
    int center;       /* -1 for a double bond */
    int neighbors[4];
} vv_inchi_stereo;

typedef struct { int a, b, order; } vv_inchi_bond;

/* Standard InChI of a structure, or NULL with *code set (inchi_api.h RetValGetINCHI). *message: what the library says about
   it, or NULL. Both are released with vv_inchi_free. */
char *vv_inchi_make(const vv_inchi_atom *atoms, int atomCount, const vv_inchi_bond *bonds, int bondCount,
                    const vv_inchi_stereo *stereo, int stereoCount, int milliseconds, int *code, char **message);

/* Standard InChIKey (27 characters and a zero). 0 when it worked. */
int vv_inchi_key(const char *inchi, char key[28]);

/* Structure of an InChI. The counts hold the room in the arrays before and what was written after. 0 when it worked, -1 when there
   is no room, else the library's code. */
int vv_inchi_read(const char *inchi, int milliseconds, vv_inchi_atom *atoms, int *atomCount, vv_inchi_bond *bonds, int *bondCount,
                  vv_inchi_stereo *stereo, int *stereoCount);

const char *vv_inchi_version(void);
void vv_inchi_free(char *text);

#endif
