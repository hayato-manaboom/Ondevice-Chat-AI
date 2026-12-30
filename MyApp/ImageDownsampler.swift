import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 添付画像を小さな JPEG に縮小する。
/// iPhone の写真（12〜48MP）をそのまま扱うと、表示やモデル入力のたびに
/// 数百 MB 単位でメモリを使い、モデルと合わせてメモリ上限を超えて落ちる原因になる。
/// Gemma 4 の画像入力は最大 280 トークン（一辺 800px 程度）なので、それ以上の解像度は不要。
nonisolated enum ImageDownsampler {
    /// 長辺の最大ピクセル数
    static let maxPixelSize = 1024

    /// 画像データを縮小し、向き（EXIF）を補正した JPEG データを返す。画像として読めなければ nil
    @concurrent
    static func downsample(_ data: Data, maxPixelSize: Int = maxPixelSize) async -> Data? {
        // 元画像を全部デコードせずに読み込む
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return nil }

        // 縮小版を直接デコードする（フル解像度の画像をメモリに展開しない）
        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, // 写真の向きを反映
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions) else { return nil }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output, UTType.jpeg.identifier as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(
            destination, image,
            [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
