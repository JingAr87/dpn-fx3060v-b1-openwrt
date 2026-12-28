#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# Build tiny (~4 KB) AArch64 ELF stub shared libraries for stock rtkbosa -c
# so BOSA calibration (Semtech GN25L95 LUT load from /config/rtkbosa_k.bin)
# runs natively without pulling in configd, libmib, libssl, libgsl, or VoIP libs.
#
# Usage: scripts/mk-rtkbosa-stubs.sh <dest-lib-dir> <stock-tree>

set -euo pipefail

DEST="${1:?missing dest lib dir}"
STOCK="${2:?missing stock tree}"
mkdir -p "$DEST"

if command -v aarch64-linux-gnu-gcc >/dev/null 2>&1; then
	TMPD=$(mktemp -d)
	trap 'rm -rf "$TMPD"' EXIT

	cat >"$TMPD/mib_stub.c" <<'EOF'
int mib_get_s(int id, void *value, int len) { (void)id; (void)value; (void)len; return 0; }
int mib_set(int id, void *value) { (void)id; (void)value; return 0; }
EOF
	aarch64-linux-gnu-gcc -shared -fPIC -O2 -Wl,-soname,libmib.so.0 \
		"$TMPD/mib_stub.c" -o "$DEST/libmib.so.0"

	cat >"$TMPD/gsl_stub.c" <<'EOF'
void *gsl_matrix_alloc(unsigned long n1, unsigned long n2) { (void)n1; (void)n2; return 0; }
void gsl_matrix_free(void *m) { (void)m; }
void gsl_matrix_set(void *m, unsigned long i, unsigned long j, double x) { (void)m; (void)i; (void)j; (void)x; }
int gsl_multifit_linear(const void *X, const void *y, void *c, void *cov, double *chisq, void *work) {
	(void)X; (void)y; (void)c; (void)cov; (void)chisq; (void)work; return -1;
}
void *gsl_multifit_linear_alloc(unsigned long n, unsigned long p) { (void)n; (void)p; return 0; }
void gsl_multifit_linear_free(void *w) { (void)w; }
void *gsl_vector_alloc(unsigned long n) { (void)n; return 0; }
void gsl_vector_free(void *v) { (void)v; }
double gsl_vector_get(const void *v, unsigned long i) { (void)v; (void)i; return 0.0; }
void gsl_vector_set(void *v, unsigned long i, double x) { (void)v; (void)i; (void)x; }
EOF
	aarch64-linux-gnu-gcc -shared -fPIC -O2 -Wl,-soname,libgsl.so.25 \
		"$TMPD/gsl_stub.c" -o "$DEST/libgsl.so.25"

	cat >"$TMPD/empty.c" <<'EOF'
int _fx3060_stub_noop(void) { return 0; }
EOF
	for so in libgslcblas.so.0 libssl.so.1.1 libcrypto.so.1.1 libcrypt.so.1 libvoip_manager.so; do
		aarch64-linux-gnu-gcc -shared -fPIC -O2 -Wl,-soname,"$so" \
			"$TMPD/empty.c" -o "$DEST/$so"
	done

	if command -v aarch64-linux-gnu-strip >/dev/null 2>&1; then
		aarch64-linux-gnu-strip --strip-unneeded \
			"$DEST/libmib.so.0" "$DEST/libgsl.so.25" \
			"$DEST/libgslcblas.so.0" "$DEST/libssl.so.1.1" \
			"$DEST/libcrypto.so.1.1" "$DEST/libcrypt.so.1" \
			"$DEST/libvoip_manager.so" 2>/dev/null || true
	fi
else
	# Portable fallback if cross-compiler is unavailable on the build host
	for so in libmib.so.0 libgsl.so.25 libgslcblas.so.0 libssl.so.1.1 libcrypto.so.1.1 libcrypt.so.1 libvoip_manager.so; do
		src=""
		for dir in "$STOCK/lib" "$STOCK/usr/lib"; do
			if [ -e "$dir/$so" ]; then
				src="$dir/$so"
				break
			fi
		done
		[ -n "$src" ] && cp -L "$src" "$DEST/$so" && chmod 0755 "$DEST/$so"
	done
fi
