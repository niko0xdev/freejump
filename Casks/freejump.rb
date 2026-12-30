cask "freejump" do
  version "0.7.30"

  on_arm do
    sha256 "92c50bbcd97820071f0b733a56b0a1f4dca110f0ee972abc2dda4c62f4500a7e"
    url "https://github.com/niko0xdev/freejump/releases/download/v#{version}/FreeJump-#{version}-arm64.dmg"
  end
  on_intel do
    sha256 "9a61b1b5d37ece5c5ffd955d98c4f1468ef264ceb527d6d02403b66be78434bc"
    url "https://github.com/niko0xdev/freejump/releases/download/v#{version}/FreeJump-#{version}-x86_64.dmg"
  end

  name "FreeJump"
  desc "Lightweight open-source macOS AI companion with safe MCP Mac control"
  homepage "https://github.com/niko0xdev/freejump"

  depends_on macos: ">= :sonoma"

  app "FreeJump.app"

  zap trash: [
    "~/Library/Application Support/FreeJump",
    "~/Library/Preferences/io.github.niko0xdev.freejump.plist",
  ]
end
