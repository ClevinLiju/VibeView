#include "CInChI.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "inchi_api.h"

static char *copied(const char *s) {
    if (!s || !*s) return NULL;
    size_t n = strlen(s) + 1;
    char *out = malloc(n);
    if (out) memcpy(out, s, n);
    return out;
}

#ifdef _WIN32
#define OPTION "/"
#else
#define OPTION "-"
#endif

char *vv_inchi_make(const vv_inchi_atom *atoms, int atomCount, const vv_inchi_bond *bonds, int bondCount,
                    const vv_inchi_stereo *stereo, int stereoCount, int milliseconds, int *code, char **message) {
    *code = inchi_Ret_ERROR;
    *message = NULL;
    if (atomCount < 1 || atomCount > 1023 || stereoCount < 0 || stereoCount > 32000) return NULL;
    inchi_Atom *a = calloc((size_t)atomCount, sizeof *a);
    inchi_Stereo0D *s = calloc((size_t)stereoCount + 1, sizeof *s);
    char *result = NULL;
    if (!a || !s) goto done;
    for (int i = 0; i < atomCount; i++) {
        memcpy(a[i].elname, atoms[i].symbol, ATOM_EL_LEN);
        a[i].elname[ATOM_EL_LEN - 1] = 0;
        a[i].x = atoms[i].x; a[i].y = atoms[i].y; a[i].z = atoms[i].z;
        a[i].charge = (S_CHAR)atoms[i].charge;
        a[i].radical = (S_CHAR)atoms[i].radical;
        a[i].isotopic_mass = (AT_NUM)atoms[i].isotope;
        a[i].num_iso_H[0] = (S_CHAR)atoms[i].hydrogens;
    }
    for (int k = 0; k < bondCount; k++) {   /* listed at one of its atoms, as the library asks */
        int x = bonds[k].a, y = bonds[k].b;
        if (x < 0 || y < 0 || x >= atomCount || y >= atomCount || x == y) goto done;
        if (a[x].num_bonds >= MAXVAL) goto done;
        int n = a[x].num_bonds++;
        a[x].neighbor[n] = (AT_NUM)y;
        a[x].bond_type[n] = (S_CHAR)bonds[k].order;
    }
    for (int k = 0; k < stereoCount; k++) {
        for (int j = 0; j < 4; j++) {
            if (stereo[k].neighbors[j] < 0 || stereo[k].neighbors[j] >= atomCount) goto done;
            s[k].neighbor[j] = (AT_NUM)stereo[k].neighbors[j];
        }
        s[k].central_atom = stereo[k].center < 0 ? NO_ATOM : (AT_NUM)stereo[k].center;
        s[k].type = (S_CHAR)stereo[k].type;
        s[k].parity = (S_CHAR)stereo[k].parity;
    }
    char options[64];
    snprintf(options, sizeof options, OPTION "AuxNone " OPTION "WM%d", milliseconds);
    inchi_Input in;
    inchi_Output out;
    memset(&in, 0, sizeof in);
    memset(&out, 0, sizeof out);
    in.atom = a;
    in.num_atoms = (AT_NUM)atomCount;
    in.stereo0D = stereoCount ? s : NULL;
    in.num_stereo0D = (AT_NUM)stereoCount;
    in.szOptions = options;
    *code = GetStdINCHI(&in, &out);
    if (*code == inchi_Ret_OKAY || *code == inchi_Ret_WARNING) result = copied(out.szInChI);
    *message = copied(out.szMessage);
    FreeStdINCHI(&out);
done:
    free(a);
    free(s);
    return result;
}

int vv_inchi_key(const char *inchi, char key[28]) {
    memset(key, 0, 28);
    return GetStdINCHIKeyFromStdINCHI(inchi, key);
}

int vv_inchi_read(const char *inchi, int milliseconds, vv_inchi_atom *atoms, int *atomCount, vv_inchi_bond *bonds, int *bondCount,
                  vv_inchi_stereo *stereo, int *stereoCount) {
    char options[32];
    snprintf(options, sizeof options, OPTION "WM%d", milliseconds);
    char *text = copied(inchi);
    if (!text) return inchi_Ret_ERROR;
    inchi_InputINCHI in;
    inchi_OutputStruct out;
    in.szInChI = text;
    in.szOptions = options;
    memset(&out, 0, sizeof out);
    int code = GetStructFromINCHI(&in, &out);
    int room[3] = {*atomCount, *bondCount, *stereoCount};
    *atomCount = *bondCount = *stereoCount = 0;
    if (code == inchi_Ret_OKAY || code == inchi_Ret_WARNING) {
        code = 0;
        if (!out.atom || out.num_atoms < 1) code = inchi_Ret_EOF;
        else if (out.num_atoms > room[0] || out.num_stereo0D > room[2]) code = -1;
        for (int i = 0; code == 0 && i < out.num_atoms; i++) {
            const inchi_Atom *a = &out.atom[i];
            vv_inchi_atom *b = &atoms[i];
            memset(b, 0, sizeof *b);
            memcpy(b->symbol, a->elname, sizeof b->symbol);
            b->symbol[5] = 0;
            b->charge = a->charge;
            b->radical = a->radical;
            b->isotope = a->isotopic_mass;
            b->hydrogens = a->num_iso_H[0];
            b->protium = a->num_iso_H[1]; b->deuterium = a->num_iso_H[2]; b->tritium = a->num_iso_H[3];
            for (int k = 0; k < a->num_bonds; k++) {
                if (a->neighbor[k] < 0 || a->neighbor[k] >= out.num_atoms) continue;
                if (*bondCount >= room[1]) { code = -1; break; }
                vv_inchi_bond c = {i, a->neighbor[k], a->bond_type[k]};
                bonds[(*bondCount)++] = c;
            }
        }
        if (code == 0) *atomCount = out.num_atoms;
        for (int k = 0; code == 0 && out.stereo0D && k < out.num_stereo0D; k++) {
            const inchi_Stereo0D *s = &out.stereo0D[k];
            vv_inchi_stereo t = {s->type, s->parity & 7, s->central_atom, {s->neighbor[0], s->neighbor[1], s->neighbor[2], s->neighbor[3]}};
            stereo[(*stereoCount)++] = t;
        }
    }
    FreeStructFromINCHI(&out);
    free(text);
    return code;
}

const char *vv_inchi_version(void) { return "1.07.5"; }
void vv_inchi_free(char *text) { free(text); }
