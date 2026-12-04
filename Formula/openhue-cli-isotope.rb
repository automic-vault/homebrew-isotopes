class OpenhueCliIsotope < Formula
  desc "Automic Vault build of OpenHue CLI"
  homepage "https://github.com/automic-vault/openhue-cli"
  url "https://github.com/automic-vault/openhue-cli/releases/download/0.27/cli-0.27.tgz"
  sha256 "3aac22467d1f89547a03607eaab90cc39fe05aad37ab903e549f5c6ea44e5b19"
  license "Apache-2.0"
  def install
    bin.install "openhue"
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/openhue version")
  end
end
