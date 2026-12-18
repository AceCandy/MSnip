cask "msnip" do
  arch arm: "arm64", intel: "x86_64"

  version "1.5.0"
  sha256 arm:   "03b55861736c9dd1a37d84cf42c4cd1aadac56da82acc75f69f9352367755caf",
         intel: "3b8a06885ec64372936a150fbf8232836e26c6184935e65811b04b9860185cbc"

  url "https://github.com/xy-tuoren/MSnip/releases/download/v#{version}/MSnip-v#{version}-macOS-#{arch}.zip"
  name "MSnip"
  name "麦截"
  desc "Screenshot, annotation, pinning, recording, OCR and translation tool"
  homepage "https://github.com/xy-tuoren/MSnip"

  depends_on macos: :sonoma

  app "MSnip.app"

  postflight_steps do
    run "/usr/bin/xattr",
        args:           ["-dr", "com.apple.quarantine", "{{appdir}}/MSnip.app"],
        writable_paths: ["MSnip.app"],
        writable_base:  :appdir
  end

  zap trash: [
    "~/Library/Application Support/MSnip",
    "~/Library/Caches/top.xy.msnip",
    "~/Library/LaunchAgents/top.xy.msnip.launch.plist",
  ]
end
