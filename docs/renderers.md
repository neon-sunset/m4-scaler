# Where ASE fits in a game renderer

Start with a renderer that exposes the resolved scene before the HUD. The [Metal demo](../demo/) does this. The integrations below are based on source inspection. No Windows game, recompile or Vulkan driver was run with ASE.

## Native Metal

Render the world at half the output width and height. Resolve MSAA, finish antialiasing and tone map to SDR BGRA8 for the first experiment. Run the 2× directional transfer, then draw the UI and present at native resolution. This preserves the HUD only if the engine supplies it separately. [Apple's spatial scaling guidance](https://developer.apple.com/videos/play/wwdc2022/10103/?time=204) describes the same placement.

- Allocate the source and destination as IOSurfaces up front. An arbitrary [Metal texture can have a nil `iosurface`](https://developer.apple.com/documentation/metal/mtltexture/iosurface). Budget a GPU copy or format conversion for each incompatible endpoint. Validate linear, HDR and sRGB behavior separately.
- The [C and Rust library](../msr/) allows one outstanding transfer per stream. Use a stream per in-flight surface pair. Metal signals a [shared event](https://developer.apple.com/documentation/metal/mtlsharedevent) when the source is ready. The scaler waits on it and signals a second event for HUD composition. Use a separate queue for composition so a wait cannot stall the next scene. Recycle a pair after the transfer and last consumer both complete.
- Include a timeout and a fallback path. A rejected transfer may never signal its destination event. Keep the existing sampler or MetalFX available for unsupported formats and systems without the private framework.

## Recompiled games

**Forza Horizon 1 ReImagined** has a particularly useful precedent. Its [macOS reconstruction patch](https://github.com/FH1-ReImagined/ForzaHorizon1-ReImagined/blob/9a42291d077f0c6a1a1a82fe53159aff2c3e0c6a/patches/rexglue-sdk/0084-macos-metalfx-gpu-reconstruction.patch#L141-L151) separates Vulkan scene preparation, native upscaling and Vulkan HUD composition. [The spatial branch](https://github.com/FH1-ReImagined/ForzaHorizon1-ReImagined/blob/9a42291d077f0c6a1a1a82fe53159aff2c3e0c6a/patches/rexglue-sdk/0084-macos-metalfx-gpu-reconstruction.patch#L781-L830) already waits and signals across queues. Try ASE there after verifying surface backing and color space. The patch selects linear MetalFX processing. The demo's SDR results do not establish equivalent output.

**RT64** [resolves the guest framebuffer and draws it before the host overlay](https://github.com/rt64/rt64/blob/d9817c68ffd7328cd0af383af124971489366e18/src/hle/rt64_present_queue.cpp#L316-L360). Scaling there would preserve the host overlay. Guest HUD elements drawn into that framebuffer would scale too. [Plume's Metal backend](https://github.com/renderbag/plume/blob/d890ac899e505fb30040e037a4037cdeca68f033/plume_metal.cpp#L1218-L1247) creates private textures, so introduce a surface-backed target or stage the resolved image. Preserve the [VI renderer's viewport, filtering and gamma](https://github.com/rt64/rt64/blob/d9817c68ffd7328cd0af383af124971489366e18/src/render/rt64_vi_renderer.cpp#L44-L86).

## Wine and DXMT

**D3D11 swapchain.** With [`DXMT_METALFX_SPATIAL_SWAPCHAIN=1`](https://github.com/3Shain/dxmt/blob/f9bff574266e135291e00099de2268738b1f72ce/src/d3d11/d3d11_swapchain.cpp#L1133-L1145), DXMT [upscales the backbuffer immediately before presentation](https://github.com/3Shain/dxmt/blob/f9bff574266e135291e00099de2268738b1f72ce/src/d3d11/d3d11_swapchain.cpp#L791-L816). An ASE option here would scale the finished HUD too. The game must actually render at a lower resolution to save shading work. D3D12 has a [separate presentation path](https://github.com/3Shain/dxmt/blob/f9bff574266e135291e00099de2268738b1f72ce/src/d3d12/d3d12_swapchain.cpp#L716-L730).

**D3D11 NGX.** [DXMT's DLSS adapter](https://github.com/3Shain/dxmt/blob/f9bff574266e135291e00099de2268738b1f72ce/src/nvngx/nvngx.cpp#L85-L145) may see the scene before UI composition. It passes jitter, depth, motion vectors and exposure to [temporal MetalFX](https://github.com/3Shain/dxmt/blob/f9bff574266e135291e00099de2268738b1f72ce/src/winemetal/unix/winemetal_unix.c#L1480-L1501). ASE takes a single image. Feeding it jittered color directly risks shimmer and discards temporal reconstruction. Keep temporal MetalFX for this contract. A spatial option needs a stable, antialiased color input and a title-specific check of HUD ordering.

Both paths [encode MetalFX inside a command buffer](https://github.com/3Shain/dxmt/blob/f9bff574266e135291e00099de2268738b1f72ce/src/dxmt/dxmt_context.cpp#L1163-L1215). Implement a new operation in the [native WineMetal bridge](https://github.com/3Shain/dxmt/blob/f9bff574266e135291e00099de2268738b1f72ce/src/winemetal/unix/winemetal_unix.c#L1504-L1514) with explicit producer and consumer synchronization. Calling a synchronous scaler while recording the buffer could read the previous frame.

## Vulkan on macOS

**MoltenVK** [imports an IOSurface at image creation](https://github.com/KhronosGroup/MoltenVK/blob/5189f8de86ec365860f63bf1da736815cfaea5cd/MoltenVK/MoltenVK/GPUObjects/MVKImage.mm#L1318-L1345). Check [`VK_EXT_metal_objects`](https://docs.vulkan.org/features/latest/features/proposals/VK_EXT_metal_objects.html), chain `VkImportMetalIOSurfaceInfoEXT` into matching images, and coordinate Vulkan submissions with shared events. [Faceship's Rust bridge](https://github.com/tangerineturtle1/Faceship/blob/5ef26a5f22b28902c200c468a19e5d43c45f18e8/crates/render/src/metalfx.rs#L50-L110) exports a timeline semaphore as a Metal shared event. [DiRT 2 Recomp](https://github.com/XITRIX/Dirt-2-Recomp/blob/188336ddea4b0079440bed1cb5decd17adc38628/platform/apple/metalfx.mm#L117-L154) demonstrates a later DXVK present hook with optional MSAA resolve and output blit. Both use MetalFX.

**KosmicKrisp** [advertises `VK_EXT_external_memory_metal`](https://gitlab.freedesktop.org/mesa/mesa/-/blob/83f308a58e9c16c5730690944be77f639149bb1d/src/kosmickrisp/vulkan/kk_physical_device.c#L182-185) but the [image capability check](https://gitlab.freedesktop.org/mesa/mesa/-/blob/83f308a58e9c16c5730690944be77f639149bb1d/src/kosmickrisp/vulkan/kk_image.c#L444-473) and [memory import path](https://gitlab.freedesktop.org/mesa/mesa/-/blob/83f308a58e9c16c5730690944be77f639149bb1d/src/kosmickrisp/vulkan/kk_device_memory.c#L115-133) accept only Metal heaps among Metal handles. A heap cannot substitute for an IOSurface. The [drawable binding](https://gitlab.freedesktop.org/mesa/mesa/-/blob/83f308a58e9c16c5730690944be77f639149bb1d/src/kosmickrisp/vulkan/kk_wsi.c#L51-69) is for swapchain images. Direct integration needs a backend change or a separate staging path. Recheck handle support on the installed driver.

## Compare the render paths

Run from the repository root. Omit the FPS cap for maximum throughput.

```sh
make viewport
./viewport --pipeline ase 60
./viewport --pipeline linear 60
./viewport --pipeline metalfx 60
./viewport --pipeline native 60
```

These tests compare offscreen rendering. For an actual game, compare matched quality and frame caps. Record missed deadlines, input latency, added copies and energy per displayed frame. A faster transfer alone cannot establish lower system energy or lower input latency.
