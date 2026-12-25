CFLAGS = -O3 -Wall -Wextra -Werror -fobjc-arc -framework Foundation
PRIVATE = $(shell xcrun --show-sdk-path)/System/Library/PrivateFrameworks

all: scaler observe

scaler: scaler.m
	xcrun clang $(CFLAGS) -F$(PRIVATE) -framework IOSurfaceAccelerator -framework IOSurface -framework VideoToolbox -framework CoreVideo $< -o $@

observe: observe.m
	xcrun clang $(CFLAGS) -framework IOKit -lIOReport $< -o $@
