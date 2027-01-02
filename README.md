# DepthProbe Hand 3.3

iPhone front TrueDepth USB capture client for scanning one stationary object. iOS 17 or later. Hold the display towards the subject in portrait with the TrueDepth module at the top. Rotate the on-screen preview in 90-degree steps if necessary. This leaves transmitted color, calibration and depth in sensor coordinates. A compatible desktop receiver and an Apple USB connection are required. No signing identity or physical capture is included.

- **定位纸** streams synchronized unmirrored color and calibrated depth with optional three-sample denoising on stable pixels. A printed marker board is required at the receiver.
- **免纸框选** uses ARKit front capture with world tracking on supported devices. Leave the back camera uncovered. The receiver chooses a region of interest. This path requires device validation and uses no face anchors.
- Tap **开启 USB** to start. The TCP listener binds only to the phone's loopback interface. The desktop requests each image via USB multiplexing. Backgrounding stops the stream. This client does not save scans to the camera roll.
- The experimental Hand app has a separate bundle identifier. The previous Orbit branch retains the offline 3.0 scanner.
- Build from this directory on macOS with Xcode using `bash ios/build-unsigned.sh`. The workflow tests encoding and filtering with synthetic input. The unsigned IPA requires personal device signing before installation.

The desktop software, mechanical design and private capture data are outside this repository. Neither build success nor unit tests establish real measurement accuracy.

The viewfinder uses native SwiftUI Liquid Glass controls on iOS 26 and 27. Reduced Transparency and older systems use bordered controls. The central reticle stays separate from the controls.
