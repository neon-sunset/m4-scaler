CFLAGS = -O3 -Wall -Wextra -Werror -fobjc-arc -framework Foundation
PRIVATE = $(shell xcrun --show-sdk-path)/System/Library/PrivateFrameworks
SCALER = -F$(PRIVATE) -framework IOSurfaceAccelerator -framework IOSurface -framework CoreVideo

all: scaler observe

scaler: scaler.m ase.h
	xcrun clang $(CFLAGS) $(SCALER) -framework VideoToolbox $< -o $@

observe: observe.m
	xcrun clang $(CFLAGS) -framework IOKit -lIOReport $< -o $@

viewport: demo/viewport.m demo/hud.m demo/world.metal ase.h libmsr.a
	xcrun clang $(CFLAGS) $(SCALER) -framework AppKit -framework CoreGraphics -framework ImageIO \
		-framework Metal -framework MetalKit -framework MetalFX libmsr.a demo/viewport.m demo/hud.m -o $@

msr.o: msr/msr.m msr/msr.h
	xcrun clang -O3 -Wall -Wextra -Werror -fobjc-arc -c $< -o $@

libmsr.a: msr.o
	xcrun ar rcs $@ $<

async-test: probes/async.m libmsr.a
	xcrun clang $(CFLAGS) -framework Metal -framework CoreVideo -framework IOSurface $< libmsr.a -o $@

features: probes/features.m ase.h
	xcrun clang $(CFLAGS) $(SCALER) $< -o $@

vt: probes/vt.m
	xcrun clang $(CFLAGS) -framework VideoToolbox -framework CoreVideo -framework IOSurface $< -o $@

color: probes/color.m ase.h
	xcrun clang $(CFLAGS) $(SCALER) -framework HDRProcessing $< -o $@

stats: probes/stats.m ase.h
	xcrun clang $(CFLAGS) $(SCALER) -framework ASEProcessing $< -o $@

latency: probes/latency.m libmsr.a
	xcrun clang $(CFLAGS) -framework Metal -framework CoreVideo -framework IOSurface $< libmsr.a -o $@

formats: probes/formats.m ase.h
	xcrun clang $(CFLAGS) $(SCALER) $< -o $@
