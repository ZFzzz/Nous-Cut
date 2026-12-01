# 构建时需要的模型 · Model weights for source builds

完整安装包已包含各端的本地模型。此页供从源码构建的人使用。

The full installers already include the platform’s local models. These instructions apply when building from source.

1. 在 [Releases](https://github.com/ZFzzz/Nous-Cut/releases/tag/mobile-preview-2026-12-01) 下载所有文件名以 `Nous-Cut-build-models.tar.gz.part-` 开头的分卷和 `build-models.sha256`，放入同一个目录。Download all model archive parts and the checksum file into the same directory.
2. 在下载目录运行 `shasum -a 256 -c build-models.sha256`。Verify the parts in the download directory.
3. 在源码根目录运行以下命令，把 `/path/to/downloads` 换成实际下载目录。Run this from the source checkout, replacing the path with your download directory.

~~~sh
cat /path/to/downloads/Nous-Cut-build-models.tar.gz.part-* | tar -xzf -
python3 ios/prepare-model-bundle.py --profile full
~~~

[iOS 构建](ios-source-build.md) · [Android 构建](android-source-build.md) · [模型及组件许可证](../ios/ThirdPartyNotices.md)
