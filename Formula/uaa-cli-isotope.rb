class UaaCliIsotope < Formula
  desc "Automic Vault build of UAA CLI"
  homepage "https://github.com/automic-vault/uaa-cli"
  url "https://github.com/automic-vault/uaa-cli/releases/download/v0.24.0/cli-0.24.0.tgz"
  sha256 "312e052b21b8edc3d6fb1b1d6d7219835a071892ca9909a14e85455c53fe20bb"
  license "Apache-2.0"
  def install
    bin.install "uaa"
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/uaa version")
  end
end
