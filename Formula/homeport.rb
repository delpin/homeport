class Homeport < Formula
  desc "Start, stop and watch local dev servers from one Mac app, shared over MCP"
  homepage "https://github.com/delpin/homeport"
  url "https://github.com/delpin/homeport/archive/refs/tags/v1.4.1.tar.gz"
  sha256 "373edff166c1252fa6561d2987c0d106e7cb8863e369c78102a44659f4128337"
  license "MIT"
  head "https://github.com/delpin/homeport.git", branch: "main"

  bottle do
    root_url "https://github.com/delpin/homeport/releases/download/v1.4.1"
    sha256 cellar: :any_skip_relocation, all: "e74c23ca2ebd0a53688ed577782c26611ca11b438902d57db2bef081b902f8b3"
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
