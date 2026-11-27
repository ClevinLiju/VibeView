// Minimal CBLAS declarations used by VibeView on Linux. Linked against libblas.so, which on Debian/Ubuntu
// is provided by the reference BLAS (libblas3) or, preferably, OpenBLAS (libopenblas0) via update-alternatives.
// Both export the standard CBLAS symbols; declaring them here avoids depending on a particular cblas.h path.
#ifndef VIBEVIEW_CBLAS_SHIM_H
#define VIBEVIEW_CBLAS_SHIM_H

typedef enum CBLAS_ORDER { CblasRowMajor = 101, CblasColMajor = 102 } CBLAS_ORDER;
typedef enum CBLAS_TRANSPOSE { CblasNoTrans = 111, CblasTrans = 112, CblasConjTrans = 113 } CBLAS_TRANSPOSE;

void cblas_dgemm(CBLAS_ORDER order, CBLAS_TRANSPOSE transA, CBLAS_TRANSPOSE transB,
                 int m, int n, int k, double alpha, const double *a, int lda,
                 const double *b, int ldb, double beta, double *c, int ldc);
double cblas_ddot(int n, const double *x, int incx, const double *y, int incy);
void cblas_daxpy(int n, double alpha, const double *x, int incx, double *y, int incy);
void cblas_dscal(int n, double alpha, double *x, int incx);

#endif
