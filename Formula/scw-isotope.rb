class ScwIsotope < Formula
  desc "Automic Vault signed build of the Scaleway CLI"
  homepage "https://github.com/automic-vault/scaleway-cli"
  url "https://github.com/automic-vault/scaleway-cli/releases/download/v2.69.0/cli-2.69.0.tgz"
  sha256 "a3fe109243cdf6ab8a83621b280e11936dab178de12bea40e66d5d3b2b2e4a8f"
  license "Apache-2.0"

  depends_on arch: :arm64
  depends_on :macos
  conflicts_with "scaleway-cli", because: "both install scw"

  def install
    system "/usr/bin/codesign", "--verify", "--strict", "-R",
           '=identifier "scw" and anchor apple generic and certificate leaf[subject.OU] = "ZU76A67LGU"', "scw"
    libexec.install "scw"
    (bin/"scw").write <<~SH
      #!/bin/sh
      if [ ! -x /usr/local/bin/av ] || [ ! -x /usr/local/bin/scw ]; then
        echo 'Run av harden scw to install the protected launcher.' >&2
        exit 1
      fi
      exec /usr/local/bin/av __scw /usr/local/bin/scw "$@"
    SH
    (bin/"scw").chmod 0755
  end

  def caveats
    <<~EOS
      Run `av harden scw` to install the protected launcher. Automic Vault
      pins its own verified release. Formula upgrades leave that pin intact.
    EOS
  end

  test do
    assert_predicate bin/"scw", :executable?
    system "/usr/bin/codesign", "--verify", "--strict", libexec/"scw"
    ENV["SCW_DISABLE_CHECK_VERSION"] = "true"
    ENV["SCW_CONFIG_PATH"] = testpath/"missing.yaml"
    assert_match version.to_s, shell_output("#{libexec}/scw version")
    unless File.executable?("/usr/local/bin/av") && File.executable?("/usr/local/bin/scw")
      assert_match "av harden scw", shell_output("#{bin}/scw version 2>&1", 1)
    end
  end
end
