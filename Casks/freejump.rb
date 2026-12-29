cask "freejump" do
  version "0.7.27"

  on_arm do
    sha256 "65a941c7db075fc7b1c7176a030d0d903b219a504a67d84db0e07826cd13d9cf"
    url "https://github.com/niko0xdev/freejump/releases/download/v#{version}/FreeJump-#{version}-arm64.dmg"
  end
  on_intel do
    sha256 "019ff50a0bd8db28251c190dfc57f21fa7b8109c0e02cacbc6efa62d089d7a08"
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
