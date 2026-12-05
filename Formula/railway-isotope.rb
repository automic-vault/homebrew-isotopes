class RailwayIsotope < Formula
  desc "Automic Vault build of Railway CLI"
  homepage "https://github.com/automic-vault/railway-cli"
  url "https://github.com/automic-vault/railway-cli/releases/download/v5.77.2/cli-5.77.2.tgz"
  sha256 "8f3dfde3dcfe7dcfff5c0f38a749699fe669ce7f5405ec6fe3bf61bb0fb1c11a"
  license "MIT"
  conflicts_with "railway", because: "both install `railway`"

  def install
    bin.install "railway"
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/railway --version")
  end
end
