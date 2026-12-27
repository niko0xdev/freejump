cask "freejump" do
  version "0.7.25"

  on_arm do
    sha256 "fe401399865317aa3e9ecfb68b4c7f4f5762b45e24b21acba76b4c5b0207df65"
    url "https://github.com/niko0xdev/freejump/releases/download/v#{version}/FreeJump-#{version}-arm64.dmg"
  end
  on_intel do
    sha256 "c1cb7557129c91a22205c6d85021d452af11fca79785363b14a3e7d71f63d1de"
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
