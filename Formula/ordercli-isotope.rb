class OrdercliIsotope < Formula
  desc "Automic Vault build of ordercli"
  homepage "https://github.com/automic-vault/ordercli"
  url "https://github.com/automic-vault/ordercli/releases/download/v0.2.6/cli-0.2.6.tgz"
  sha256 "f0ac51dc83681ca8d6924c5d42d2379d77436fdc6ea57be602b7023603babb93"
  license "MIT"
  def install
    bin.install "ordercli"
  end

  test do
    assert_match "multi-provider order CLI", shell_output("#{bin}/ordercli --help")
  end
end
