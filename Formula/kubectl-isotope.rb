class KubectlIsotope < Formula
  desc "Automic Vault build of kubectl"
  homepage "https://github.com/automic-vault/kubectl"
  url "https://github.com/automic-vault/kubectl/releases/download/v1.38.0/cli-1.38.0.tgz"
  sha256 "2164f36cfa47315fb439788ca38bd1f7469778558a1efd9dfc0bdb0a704a3a14"
  license "Apache-2.0"
  conflicts_with "kubernetes-cli", because: "both install `kubectl`"

  def install
    bin.install "kubectl"
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/kubectl version --client")
  end
end
