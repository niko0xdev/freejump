cask "freejump" do
  version "0.7.11"

  on_arm do
    sha256 "9ab53fa4053fb4919f3d2bd89e415f4638817caab0c34af3b618ff0c92edaf16"
    url "https://github.com/niko0xdev/freejump/releases/download/v#{version}/FreeJump-#{version}-arm64.dmg"
  end
  on_intel do
    sha256 "33a18a172bfc8040951dcc5034afcadcfd44d08d3b6ea8ba7ad279cd6618a125"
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
