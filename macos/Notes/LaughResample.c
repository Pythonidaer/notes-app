#include "soxr.h"

/// Resamples one float channel with libsoxr at the high-quality setting librosa calls `soxr_hq`.
/// Returns the number of output samples, or -1 when libsoxr reports an error.
int laugh_resample_soxr(const float *input, int inputCount, double inputRate,
                        float *output, int outputCapacity, double outputRate) {
    soxr_io_spec_t io = soxr_io_spec(SOXR_FLOAT32_I, SOXR_FLOAT32_I);
    soxr_quality_spec_t quality = soxr_quality_spec(SOXR_HQ, 0);
    size_t consumed = 0;
    size_t produced = 0;
    soxr_error_t error = soxr_oneshot(inputRate, outputRate, 1,
                                       input, (size_t)inputCount, &consumed,
                                       output, (size_t)outputCapacity, &produced,
                                       &io, &quality, NULL);
    if (error != 0) return -1;
    return (int)produced;
}
