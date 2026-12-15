# Apple Product Bezels

Import the official front-facing PNGs supplied in the [Apple Design Resources downloads](https://developer.apple.com/design/resources/#product-bezels) after reviewing and accepting the license in each disk image. Follow the [Apple Product Images guidelines](https://developer.apple.com/app-store/marketing/guidelines/#apple-product-images) for the finished compositions.

Copy the original PNGs into the ignored `Publication/AppStore/.cache/apple-bezels/` directory using these filenames:

| Filename | Apple bezel |
| --- | --- |
| `iphone.png` | iPhone 18 Pro Max Black, front |
| `iphone-silver.png` | iPhone 18 Pro Max Silver, front |
| `watch.png` | Apple Watch Ultra 4 (2026), Natural + Ocean Band Translucent Gray |
| `duo-outer.png` | iPhone Duo Night Sky, Outer Closed Portrait |
| `duo-inner.png` | iPhone Duo Night Sky, Inner Open Landscape |

Run `npm --prefix Publication/AppStore run prepare-assets -- --apple`. The importer checks each PNG against the archive path and checksum in `apple-bezels.json`. It keeps the PNG bytes unchanged, measures each screen aperture, produces a mask for the app screenshot, and publishes the standard mockup manifest in the local cache. The Apple originals and generated frame copies stay in the ignored cache.
