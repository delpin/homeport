class Homeport < Formula
  desc "Start, stop and watch local dev servers from one Mac app, shared over MCP"
  homepage "https://github.com/delpin/homeport"
  url "https://github.com/delpin/homeport/archive/refs/tags/v1.4.0.tar.gz"
  sha256 "c82231eb274622210acc0264e43f8d604070c79791a38c6add589d3de36b628b"
  license "MIT"
  head "https://github.com/delpin/homeport.git", branch: "main"

  bottle do
    root_url "https://github.com/delpin/homeport/releases/download/v1.4.0"
    sha256 cellar: :any_skip_relocation, all: "fac7bd729639e01830a7f7d2b39c06e5cff5b108ebe5703397a2136b8c1b3c2f"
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
