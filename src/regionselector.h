#pragma once

#include "capture.h"

#include <functional>

namespace RegionSelector {

enum class Target { Region, Window, Screen };
using Completion = std::function<void(QImage, Target)>;

// Called on the GUI thread after the overlays close. A null window image means
// the selected window was unavailable. Other null results denote cancellation.
void start(const QList<CaptureFrame> &frames, const QList<CaptureWindow> &windows, Completion done);

} // namespace RegionSelector
