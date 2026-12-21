class OrdercliIsotope < Formula
  desc "Automic Vault build of ordercli"
  homepage "https://github.com/automic-vault/ordercli"
  url "https://github.com/automic-vault/ordercli/releases/download/v0.2.5/cli-0.2.5.tgz"
  sha256 "e267daa731f18e94d42a04f1eb43c1de240885fd7b12c4dbf54749f20170ba86"
  license "MIT"
  def install
    bin.install "ordercli"
  end

  test do
    assert_match "multi-provider order CLI", shell_output("#{bin}/ordercli --help")
  end
end
