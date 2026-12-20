cask "msnip" do
  arch arm: "arm64", intel: "x86_64"

  version "1.5.1"
  sha256 arm:   "2dcab1f248cc0f9df5cd8d9bb2d1fdd0d9835e61a4f43c496cb0c6c581237384",
         intel: "0664eb2b8ec2381fc665aef8a463c755fa2a25f1dd6f5f55429ec8bca7868ead"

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
