# Nous Cut iOS third-party components

This notice describes the Nous Cut iOS build produced by `ios/build-standalone.sh`.

Concat 0.2.13 is included at commit `22dcbdc776e4906d43a343f309c61e09bdf3c239` with iOS integration changes. Its AGPL-3.0 license is retained in `Concat-AGPL-3.0.txt`. The original upstream component notices are retained in `Concat-Upstream-Notices.md`.

The iOS build statically links FFmpeg 8.1 configured with GPL support and x264 `b35605a`. FFmpeg's GPL text is in `FFmpeg-GPL-2.0.txt` and x264's text is in `x264-GPL-2.0.txt`. libvpx 1.17.0 and libaom 3.13.1 provide VP9 and AV1 encoding. Their license and patent notice files accompany this notice. The media source archives and iOS build script are included in the corresponding source package.

OpenCut's subtitle parsers are adapted from commit `cf5e79e919144200294fb9fed22a222592a0aeea` under MIT. `OpenCut-MIT.txt` and `OpenCut-Source.md` preserve their license and source attribution.

OpenFilm's caption utilities are adapted from commit `c386aeb789f32e065f988eeb47fb7615cee07619` under MIT. `OpenFilm-MIT.txt` and `OpenFilm-Source.txt` preserve their license and source attribution.

ONNX Runtime 1.28.0 is linked through ort 2.0.0-rc.13. Microsoft's MIT text is retained in `ONNXRuntime-LICENSE.txt`, copied from the local ONNX Runtime 1.19.2 Python distribution. The iOS prebuilt archive supplied by pyke contains the static library. The source distribution retains ort's pinned download URLs and archive hashes.

whisper.cpp is linked through the Concat-patched whisper-rs-sys crate. Its MIT license is retained in `whisper.cpp-LICENSE.txt`. Concat's embedded speech and cutout model attributions accompany this notice. The MI-GAN model license is in `MI-GAN-LICENSE`.

The fonts embedded by Concat retain their individual license files in `Concat-Fonts`. Nous Cut's bundled serif font retains its OFL file in the application's `Fonts` directory. The application interface uses the system PingFang family.

The corresponding source package includes the Concat, OpenCut and OpenFilm sources, iOS changes, Rust dependency sources, license files, dependency locks, and build instructions. Dependency sources retain their original license files.

LaMa image inpainting model (`lama_fp32.onnx`) is distributed under Apache License 2.0. The license accompanies the app as `LaMa-LICENSE.txt`. Model source: https://huggingface.co/Carve/LaMa-ONNX. LaMa upstream: https://github.com/advimman/lama.

ViTMatte Small Composition-1k weights are available under Apache License 2.0, included as `LaMa-LICENSE.txt`. The ONNX conversion is downloaded from https://huggingface.co/Xenova/vitmatte-small-composition-1k and the original model is at https://huggingface.co/hustvl/vitmatte-small-composition-1k. The upstream ViTMatte implementation is under MIT, included as `ViTMatte-MIT.txt`; source: https://github.com/hustvl/ViTMatte.

The standard iOS app bundles the following additional model weights.

- Robust Video Matting MobileNetV3, GPL-3.0, `RVM-GPL-3.0.txt`; https://github.com/PeterL1n/RobustVideoMatting.
- SlimSAM-77 encoder and decoder, Apache-2.0, `LaMa-LICENSE.txt`; https://github.com/czg1225/SlimSAM, ONNX conversion https://huggingface.co/Xenova/slimsam-77-uniform.
- Whisper Base multilingual, MIT, `Whisper-MIT.txt`; https://github.com/openai/whisper, converted weights https://huggingface.co/ggerganov/whisper.cpp.

The full model build also contains the following weights.

- IS-Net general-use, Apache-2.0, `LaMa-LICENSE.txt`; https://github.com/xuebinqin/DIS, ONNX distribution https://github.com/danielgatis/rembg.
- Real-ESRGAN general x4v3, BSD-3-Clause, `Real-ESRGAN-BSD-3-Clause.txt`; https://github.com/xinntao/Real-ESRGAN, ONNX conversion https://huggingface.co/CoderViking/realesr-general-x4v3-onnx.
- Spleeter two-stem vocals and accompaniment, MIT, `Spleeter-MIT.txt`; https://github.com/deezer/spleeter, ONNX conversion https://huggingface.co/csukuangfj/sherpa-onnx-spleeter-2stems-fp16.
- Whisper Tiny, Small, and English variants, MIT, `Whisper-MIT.txt`; https://github.com/openai/whisper, converted weights https://huggingface.co/ggerganov/whisper.cpp.
- Chatterbox Turbo, MIT, `Chatterbox-MIT.txt`; https://github.com/resemble-ai/chatterbox, ONNX conversion https://huggingface.co/ResembleAI/chatterbox-turbo-ONNX.
