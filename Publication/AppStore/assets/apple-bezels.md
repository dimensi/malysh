# Apple Product Bezels

Import the official front-facing PNGs supplied in the [Apple Design Resources downloads](https://developer.apple.com/design/resources/#product-bezels) after reviewing and accepting the license in each disk image. Follow the [Apple Product Images guidelines](https://developer.apple.com/app-store/marketing/guidelines/#apple-product-images) for the finished compositions.

Copy the original PNGs into the ignored `Publication/AppStore/.cache/apple-bezels/` directory using these filenames:

| Filename | Apple bezel |
| --- | --- |
| `iphone.png` | iPhone 18 Pro Max, front |
| `iphone-silver.png` | iPhone 18 Pro Max Silver, front |
| `watch.png` | Apple Watch Ultra 4 (2026), front |
| `duo-outer.png` | iPhone Duo, closed, front |
| `duo-inner.png` | iPhone Duo, open, front |

Run `npm --prefix Publication/AppStore run prepare-assets -- --apple`. It keeps the PNG bytes unchanged, measures each transparent screen, produces a mask for the app screenshot, and publishes the standard mockup manifest in the local cache. The Apple originals and generated frame copies stay in the ignored cache.
