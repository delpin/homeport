class Homeport < Formula
  desc "Start, stop and watch local dev servers from one Mac app, shared over MCP"
  homepage "https://github.com/delpin/homeport"
  url "https://github.com/delpin/homeport/archive/refs/tags/v1.3.0.tar.gz"
  sha256 "02291f8c97eec859033b77d12f570e23c546e0ac67ad5abd6b37d4f0e47925d3"
  license "MIT"
  head "https://github.com/delpin/homeport.git", branch: "main"

  bottle do
    root_url "https://github.com/delpin/homeport/releases/download/v1.3.0"
    sha256 cellar: :any_skip_relocation, all: "84562c1531a1f84978010f3bc1a25bd272ebd2af3519a4874bd302f4a39f46ed"
  end

  depends_on macos: :sonoma

  def install
    ENV["VERSION"] = version.to_s
    ENV["SWIFT_FLAGS"] = "--disable-sandbox" # Homebrew already builds in its own sandbox
    system "./scripts/build.sh"
    prefix.install "build/Homeport.app"
    bin.install "scripts/homeport"
  end

  def caveats
    <<~EOS
      Open the app (the first run also puts it into ~/Applications):
        homeport

      Connect Claude Code:
        claude mcp add --scope user homeport -- #{opt_bin}/homeport mcp
    EOS
  end

  test do
    request = '{"jsonrpc":"2.0","id":1,"method":"tools/list"}'
    assert_match "start_command", pipe_output("#{bin}/homeport mcp", "#{request}\n", 0)
  end
end
