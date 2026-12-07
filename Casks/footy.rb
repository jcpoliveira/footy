# version and sha256 are updated by .github/workflows/release.yml on every release.
cask "footy" do
  version "0.0.4"
  sha256 "0b88b022faf6ab13e2a4073ffef1c46bff76f758e211f47925839a1ac88b2b98"

  url "https://github.com/jcpoliveira/footy/releases/download/v#{version}/Footy-#{version}.zip"
  name "Footy"
  desc "Menu bar app that reads text aloud with local text-to-speech models"
  homepage "https://github.com/jcpoliveira/footy"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Footy.app"

  zap trash: [
    "~/Library/Application Support/Footy",
    "~/Library/Preferences/io.github.jcpoliveira.footy.plist",
    # Bundle id of 0.0.4 and earlier; Footy moves it to the new id on first launch.
    "~/Library/Preferences/dev.jco.footy.plist",
  ]

  caveats <<~EOS
    Footy is not notarized (ad-hoc signed only), so macOS blocks the first launch.
    Allow it once in System Settings → Privacy & Security → "Open Anyway", or run:
      xattr -dr com.apple.quarantine #{appdir}/Footy.app

    Footy needs Accessibility permission to read the selected text
    (System Settings → Privacy & Security → Accessibility).
  EOS
end
