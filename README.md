# Atmora

*Bring the sky to your desktop.*

Weather for your Mac's desktop: snow that piles up on your windows and the Dock, rain with
lightning, cherry blossom, autumn leaves, fireworks, fireflies, starfall and the northern lights.
Play with the snow (snowballs, snowmen, a slingshot, a snowplough), meet the fox, decorate
Christmas trees, and ring the bells for Santa.

## Build

    ./build.sh                 # developer build: build/Atmora.app (unlocked, ad hoc signed)
    RELEASE=1 SIGN_IDENTITY="Developer ID Application: …" ./build.sh   # release build

Needs the Swift toolchain (Command Line Tools); no Xcode. Sparkle is fetched by SwiftPM.

## Licensing

Dodo Payments licence keys, checked through Dodo's public licence endpoints (activate, validate,
deactivate on `https://live.dodopayments.com`). Pay once for 1, 3 or 5 Macs, or Unlimited; free
updates within the major version bought. Set the plans in `Info.plist` → `AtmoraPlans` (name,
`pdt_…` product id, display price). The key and this Mac's instance id are
kept in the Keychain; the app checks at launch and daily, and only a clear "not valid" locks it.
Developer builds (without `RELEASE=1`) unlock without a key. `DODO_TEST=1 ./build.sh` builds
against Dodo's test mode (test servers, checkout and the `AtmoraPlansTest` products) with the
licence required, for trying the purchase and unlock flow with test cards.

## Updates

Sparkle 2. Set `SUFeedURL` in `Info.plist`; the public key is `SUPublicEDKey`, the private key is
in your login Keychain under the account `atmora`. To publish: build a signed and notarised
release, zip it, then run
`.build/artifacts/sparkle/Sparkle/bin/generate_appcast --account atmora <folder>` and upload
the folder's files.

## Tests

    build/Atmora.app/Contents/MacOS/Atmora --snapshot snow 60 out.png [--play|--sling|--plough|--fox|--trees|--santa|--views]

renders the scene offscreen (no screen access needed).
