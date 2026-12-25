CFLAGS = -O3 -Wall -Wextra -Werror -fobjc-arc -framework Foundation
PRIVATE = $(shell xcrun --show-sdk-path)/System/Library/PrivateFrameworks
SCALER = -F$(PRIVATE) -framework IOSurfaceAccelerator -framework IOSurface -framework CoreVideo

all: scaler observe

scaler: scaler.m ase.h
	xcrun clang $(CFLAGS) $(SCALER) -framework VideoToolbox $< -o $@

observe: observe.m
	xcrun clang $(CFLAGS) -framework IOKit -lIOReport $< -o $@

viewport: demo/viewport.m demo/hud.m demo/world.metal ase.h
	xcrun clang $(CFLAGS) $(SCALER) -framework AppKit -framework CoreGraphics -framework ImageIO \
		-framework Metal -framework MetalKit demo/viewport.m demo/hud.m -o $@
