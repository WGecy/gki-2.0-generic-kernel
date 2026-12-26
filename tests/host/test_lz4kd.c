/* Host-side regression test for the scalar LZ4KD codec. */
#include <stdio.h>
#include <stdlib.h>
#include "lz4kd.h"

#define PAGE_SIZE 4096U
#define OUT_CAP   16384U
#define OUT_GUARD 64U

static uint64_t rng_state = 0x9e3779b97f4a7c15ULL;

static uint32_t next_u32(void)
{
	uint64_t x = rng_state;
	x ^= x >> 12;
	x ^= x << 25;
	x ^= x >> 27;
	rng_state = x;
	return (uint32_t)((x * 2685821657736338717ULL) >> 32);
}

static void fill_random(unsigned char *p, size_t len)
{
	for (size_t i = 0; i < len; i++)
		p[i] = (unsigned char)next_u32();
}

/* Periodic data forces the decoder to expand matches with offset 1..31. */
static void fill_periodic(unsigned char *p, size_t len, unsigned period)
{
	unsigned char pattern[32];
	fill_random(pattern, period);
	if (period == 1)
		pattern[0] = 0x5a;
	for (size_t i = 0; i < len; i++)
		p[i] = pattern[i % period];
}

static int check_guard(const unsigned char *p, size_t n, unsigned char value)
{
	for (size_t i = 0; i < n; i++)
		if (p[i] != value)
			return 0;
	return 1;
}

static int ordinary_roundtrip(unsigned char *state, unsigned char *in,
			      unsigned char *out, const char *label, int require_compressed)
{
	for (size_t i = 0; i < OUT_GUARD; i++)
		out[OUT_CAP - OUT_GUARD + i] = 0xa5;
	int enc = crystal_lz4kd_encode(state, in, out, PAGE_SIZE, OUT_CAP, 0);
	if (enc == 0) {
		if (require_compressed) {
			fprintf(stderr, "FAIL ordinary %s: expected compressible input\n", label);
			return 1;
		}
		return 0;
	}
	if (enc < 0 || (unsigned)enc > OUT_CAP - OUT_GUARD) {
		fprintf(stderr, "FAIL ordinary %s: bad encoder result %d\n", label, enc);
		return 1;
	}
	if (!check_guard(out + OUT_CAP - OUT_GUARD, OUT_GUARD, 0xa5)) {
		fprintf(stderr, "FAIL ordinary %s: output guard overwritten\n", label);
		return 1;
	}
	unsigned char *decoded = malloc(PAGE_SIZE + OUT_GUARD);
	if (!decoded)
		return 1;
	for (size_t i = 0; i < OUT_GUARD; i++)
		decoded[PAGE_SIZE + i] = 0x3c;
	int dec = crystal_lz4kd_decode(out, decoded, (unsigned)enc, PAGE_SIZE);
	int bad = dec != (int)PAGE_SIZE || memcmp(decoded, in, PAGE_SIZE) ||
		  !check_guard(decoded + PAGE_SIZE, OUT_GUARD, 0x3c);
	if (bad) {
		fprintf(stderr, "FAIL ordinary %s: dec=%d enc=%d first_diff_check_guard=%d\n",
			label, dec, enc, !check_guard(decoded + PAGE_SIZE, OUT_GUARD, 0x3c));
		for (size_t i = 0; i < 32; i++)
			fprintf(stderr, "%s%02x", i ? " " : "  decoded:", decoded[i]);
		fprintf(stderr, "\n");
	}
	free(decoded);
	return bad ? 1 : 0;
}

static int delta_roundtrip(unsigned char *state, unsigned char *combined,
			   unsigned char *compressed, unsigned char *decoded,
			   const unsigned char *ref, const unsigned char *target, size_t len)
{
	/* Encoder requires reference and target to be contiguous. */
	memcpy(combined, ref, len);
	memcpy(combined + len, target, len);
	int enc = crystal_lz4kd_encode_delta(state, combined, combined + len,
					      compressed, PAGE_SIZE, OUT_CAP, 0);
	if (enc <= 0) {
		fprintf(stderr, "FAIL delta: encoder returned %d\n", enc);
		return 1;
	}
	memcpy(decoded, ref, len);
	memset(decoded + len + PAGE_SIZE, 0x3c, OUT_GUARD);
	int dec = crystal_lz4kd_decode_delta(compressed, decoded, decoded + len,
					     (unsigned)enc, PAGE_SIZE);
	int bad = dec != (int)PAGE_SIZE || memcmp(decoded + len, target, len) ||
		  !check_guard(decoded + len + PAGE_SIZE, OUT_GUARD, 0x3c);
	if (bad) {
		size_t pos = 0;
		while (pos < len && decoded[len + pos] == target[pos])
			pos++;
		fprintf(stderr, "FAIL delta: dec=%d enc=%d first_diff=%zu got=%02x want=%02x guard_ok=%d ref_intact=%d\n",
			dec, enc, pos, pos < len ? decoded[len + pos] : 0,
			pos < len ? target[pos] : 0,
			check_guard(decoded + len + PAGE_SIZE, OUT_GUARD, 0x3c),
			memcmp(decoded, ref, len) == 0);
	}
	return bad ? 1 : 0;
}

int main(void)
{
	unsigned int state_bytes = crystal_lz4kd_encode_state_bytes_min();
	if (state_bytes < 32768U) {
		fprintf(stderr, "unexpected state size %u\n", state_bytes);
		return 2;
	}
	unsigned char *state = calloc(1, state_bytes);
	unsigned char *in = malloc(PAGE_SIZE);
	unsigned char *out = malloc(OUT_CAP);
	unsigned char *combined = malloc(2 * PAGE_SIZE);
	unsigned char *decoded = malloc(2 * PAGE_SIZE + OUT_GUARD);
	unsigned char *ref = malloc(PAGE_SIZE);
	unsigned char *target = malloc(PAGE_SIZE);
	int failures = 0;
	unsigned ordinary_ok = 0, delta_ok = 0;
	if (!state || !in || !out || !combined || !decoded || !ref || !target)
		return 2;

	for (unsigned period = 2; period <= 31; period++) {
		char label[32];
		fill_periodic(in, PAGE_SIZE, period);
		snprintf(label, sizeof(label), "repeat-offset-%u", period);
		int r = ordinary_roundtrip(state, in, out, label, 1);
		failures += r;
		if (!r)
			ordinary_ok++;
	}
	memset(in, 0, PAGE_SIZE);
	int zero_result = ordinary_roundtrip(state, in, out, "zeros", 1);
	failures += zero_result;
	if (!zero_result)
		ordinary_ok++;
	for (unsigned iter = 0; iter < 1200; iter++) {
		if ((iter % 3) == 0) {
			fill_periodic(in, PAGE_SIZE, 2 + (iter % 17));
			unsigned start = next_u32() % (PAGE_SIZE - 256);
			for (unsigned i = 0; i < 24; i++)
				in[start + (next_u32() % 192)] ^= (unsigned char)(1U << (next_u32() & 7));
		} else {
			fill_random(in, PAGE_SIZE);
			if ((iter % 3) == 1) {
				/* Mix runs into random pages without destroying incompressibility. */
				for (unsigned i = 32; i < 512; i++)
					in[i] = in[i % 19];
			}
		}
		int r = ordinary_roundtrip(state, in, out, "fuzz", 0);
		failures += r;
		if (!r)
			ordinary_ok++;
	}

	for (unsigned iter = 0; iter < 400; iter++) {
		if ((iter & 1) == 0)
			fill_random(ref, PAGE_SIZE);
		else
			fill_periodic(ref, PAGE_SIZE, 2 + (iter % 29));
		memcpy(target, ref, PAGE_SIZE);
		unsigned changes = 1 + (iter % 48);
		for (unsigned i = 0; i < changes; i++) {
			unsigned pos = next_u32() % PAGE_SIZE;
			target[pos] ^= (unsigned char)(1 + (next_u32() % 255));
		}
		if ((iter % 5) == 0) {
			/* Contiguous local edit to cover shifted/small-offset references. */
			for (unsigned i = 0; i < 48; i++)
				target[100 + i] = (unsigned char)(i % (2 + iter % 11));
		}
		int r = delta_roundtrip(state, combined, out, decoded, ref, target, PAGE_SIZE);
		failures += r;
		if (!r)
			delta_ok++;
	}

	printf("HOST_LZ4KD_RESULT ordinary_roundtrips=%u delta_roundtrips=%u failures=%d\n",
	       ordinary_ok, delta_ok, failures);
	free(state); free(in); free(out); free(combined); free(decoded); free(ref); free(target);
	return failures ? 1 : 0;
}
