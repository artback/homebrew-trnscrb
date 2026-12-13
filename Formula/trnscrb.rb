class Trnscrb < Formula
  desc "Local meeting transcription — Swift CLI + menu bar app with Whisper + ONNX"
  homepage "https://github.com/artback/trnscrb"
  url "https://github.com/artback/trnscrb/archive/refs/tags/v0.9.12.tar.gz"
  sha256 "544513b8e26ddc6bbfe42a99f727d2f6254a5300163a4006305eb7b56a5a8091"
  license "MIT"
  head "https://github.com/artback/trnscrb.git", branch: "main"

  depends_on "unzip" => :build
  depends_on :macos
  # The CLI resolves libonnxruntime via dlopen at run time (semantic search
  # and diarization). The app bundle ships its own copy; the standalone
  # CLI finds the Homebrew keg.
  depends_on "onnxruntime"

  # CTranslate2 4.9.2 runtime, taken from the prebuilt binary wheel.
  # A wheel is just a zip — extracted with unzip, no Python involved.
  # The Swift binary links against the CT2 dylib bundled inside it.
  resource "ctranslate2" do
    url "https://files.pythonhosted.org/packages/b6/76/fbf633ee7f0074794d61a936663d1ec6fccd3678dda65094eaccb6fde68f/ctranslate2-4.9.2-cp312-cp312-macosx_11_0_arm64.whl"
    sha256 "8992dd87d6cd61a07b1d5bf1c748313072e48a89984bb3393b8a835a5de2538f"
  end

  # ONNX Runtime — optional runtime dependency, dlopen'd at run time for
  # diarization; the app degrades gracefully when it is missing.
  # ORT 1.32 = C API v32; the shim needs >= 31.
  resource "onnxruntime" do
    url "https://files.pythonhosted.org/packages/6f/a4/480cd367bc135dd9951c89d461cc6af6be9302cd2ce91e231f6cb0e7ee1b/onnxruntime-1.32.0-cp312-cp312-macosx_14_0_arm64.whl"
    sha256 "d52510bbbcc880c13b826f7d75cdf33ac5cf0bb864d960000fc29ce73f0cb83e"
  end

  def install
    # Extract the runtimes from the wheels (zip files — no Python).
    lib_dir = buildpath / "runtime-libs"
    lib_dir.mkpath
    %w[ctranslate2 onnxruntime].each do |name|
      resource(name).stage do
        whl = Pathname(Dir.pwd).glob("*.whl").first
        raise "#{name} wheel not found in staged resource" if whl.nil?

        system "unzip", "-q", "-o", whl.to_s, "-d", lib_dir.to_s
      end
    end

    # CTranslate2 linker setup.
    link_dir = buildpath / "ct2-link"
    link_dir.mkpath
    ct2_main = lib_dir.glob("ctranslate2.libs/libctranslate2*").first ||
               lib_dir.glob("ctranslate2/.dylibs/libctranslate2*").first
    raise "ctranslate2 library not found in wheel" if ct2_main.nil?

    ln_s(ct2_main, link_dir / "libctranslate2-f05ccfd2.so")

    ENV["TRNSCRB_CT2_LIB_DIR"] = link_dir.to_s
    ENV["TRNSCRB_RUNTIME_LIBS"] = lib_dir.to_s

    swift_dir = buildpath / "swift"

    # SwiftPM builds into swift/.build; the .app bundle comes out of
    # swift/build/Trnscrb.app (build-app.sh bundles the CT2 + ONNX dylibs).
    ENV["HOMEBREW_NO_SANDBOX"] = "1"

    # CLI + HTTP server binaries.
    Dir.chdir(swift_dir) do
      system "swift", "build", "-c", "release", "--product", "trnscrb", "--disable-sandbox"
      system "swift", "build", "-c", "release", "--product", "trnscrb-server", "--disable-sandbox"
      system "zsh", (swift_dir / "build-app.sh").to_s
    end
    cli = swift_dir / ".build" / "release" / "trnscrb"

    # The ctranslate2 wheel's dylib carries an absolute install name
    # (/DLC/ctranslate2/...), so the freshly linked CLI records a path that
    # does not exist here. Repoint it at the keg-local copy.
    (prefix / "lib").mkpath
    cp ct2_main.realpath, prefix / "lib" / "libctranslate2.dylib"
    dep = Utils.safe_popen_read("otool", "-L", cli.to_s).lines
      .map(&:strip).find { |line| line.include?("libctranslate2") }
      &.split(" ")&.first
    if dep
      system "install_name_tool", "-change", dep,
             "@executable_path/../lib/libctranslate2.dylib", cli.to_s
    end

    bin.install cli
    bin.install swift_dir / ".build" / "release" / "trnscrb-server"
    prefix.install (swift_dir / "build" / "Trnscrb.app") => "Trnscrb.app"
  end

  def caveats
    <<~EOS
      First launch requires permissions, granted once each in
      System Settings → Privacy & Security, attributed to Trnscrb:

        Microphone              meetings and dictation
        Screen & System Audio   the other participants' audio
        Input Monitoring        the push-to-talk key
        Accessibility           typing dictation into your text box
        Automation              detecting a meeting tab in a browser

      Commands:
        trnscrb                CLI — list, search, transcribe, models, etc.

      The menu-bar app lives inside the Homebrew prefix. To get it into
      Launchpad/Spotlight (and to keep its privacy grants on a stable path),
      copy it once:

        cp -R #{prefix}/Trnscrb.app /Applications/

      Semantic search (`trnscrb search -s`) needs the on-device embedding
      model, generated once with:
        python swift/Scripts/export_search_embed.py
      Without it, search falls back to keyword matching.
    EOS
  end

  test do
    # Verify CLI binary exists and runs.
    assert_predicate prefix / "bin" / "trnscrb", :executable?
    assert_match "trnscrb", shell_output("#{bin}/trnscrb --version 2>&1")
    assert_predicate prefix / "Trnscrb.app", :directory?
  end
end
