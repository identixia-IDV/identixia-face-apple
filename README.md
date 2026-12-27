# Identixia FaceSDK for iOS and macOS

On-device face recognition, face detection, and liveness detection.

## Install

In Xcode: File > Add Package Dependencies:

```
https://github.com/identixia-IDV/identixia-face-apple
```

from version `2.0.1`. Add `IdentixiaFaceKit`, and `IdentixiaFaceUI` for the camera screens.

SwiftPM downloads the XCFramework from the public GitHub release. The same zip is also stored on Cloudflare:

```
https://downloads.identixia.com/facesdk/2.0.1/apple/IdentixiaFaceSDK-2.0.1.xcframework.zip
```

## Models, license, and grant

The Swift package does not contain models. Download the edition you licensed, or the raw files:

```
https://downloads.identixia.com/facesdk/2.0.1/models/
```

Add `config.yaml`, `license.txt`, `grant.json`, and the models to the app bundle, and `NSCameraUsageDescription` to `Info.plist`.

| Type | Models |
|---|---|
| Full | 20 mobile models, 39.7 MB |
| Liveness | 15 mobile models, 24.0 MB |
| Recognition | 16 mobile models, 25.7 MB |

A license key is required to open the models.
