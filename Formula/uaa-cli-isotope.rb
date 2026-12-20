class UaaCliIsotope < Formula
  desc "Automic Vault build of UAA CLI"
  homepage "https://github.com/automic-vault/uaa-cli"
  url "https://github.com/automic-vault/uaa-cli/releases/download/v0.25.0/cli-0.25.0.tgz"
  sha256 "a1fc43ae840fee11945fe4a689da869d80ccd9de849d43b5482aeaae08553063"
  license "Apache-2.0"
  def install
    bin.install "uaa"
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/uaa version")
  end
end
