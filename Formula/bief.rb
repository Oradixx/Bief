class Bief < Formula
  desc "Monitor AI subscription quotas in the macOS menu bar"
  homepage "https://github.com/Oradixx/Bief"
  url "https://github.com/Oradixx/Bief/releases/download/v0.4.5/Bief-0.4.5-installation.zip"
  sha256 "4c89ebbf62a1499d0714fa92c59c38d6a658156d742d45beefae3a45d5ccff69"
  license "MIT"

  depends_on macos: :ventura

  def install
    swift = Utils.safe_popen_read("/usr/bin/xcrun", "swiftc", "-version")[/Swift version (\d+(?:\.\d+)+)/, 1]
    if !swift || Version.new(swift) < "5.9"
      odie "Update the Apple Command Line Tools to build Bief with Swift 5.9 or later."
    end

    system "/bin/bash", "scripts/build.sh", libexec/"Bief.app"
    (bin/"bief").write <<~SH
      #!/bin/sh
      exec /usr/bin/open "#{opt_libexec}/Bief.app"
    SH
    chmod 0755, bin/"bief"
  end

  def caveats
    <<~EOS
      Launch Bief with the bief command, including after restarting your Mac.
      Quit Bief before upgrading it or switching installation methods.
    EOS
  end

  test do
    app = libexec/"Bief.app"
    assert_path_exists app/"Contents/MacOS/Bief"
    plist = app/"Contents/Info.plist"
    assert_predicate bin/"bief", :executable?
    assert_equal "io.github.oradixx.M5Bar", Utils.safe_popen_read(
      "/usr/bin/plutil", "-extract", "CFBundleIdentifier", "raw", "-o", "-", plist
    ).strip
    system "/usr/bin/codesign", "--verify", "--strict", app
  end
end
