cask "freejump" do
  version "0.7.12"

  on_arm do
    sha256 "364ea0301b9203c74eddaf84a5bb5852ea8a7864ddc68a5a9edd58d447c58c26"
    url "https://github.com/niko0xdev/freejump/releases/download/v#{version}/FreeJump-#{version}-arm64.dmg"
  end
  on_intel do
    sha256 "67944d155e99e72747213e20ccc288e32dd7358e67ed5e321ddd941368bfdbf6"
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
