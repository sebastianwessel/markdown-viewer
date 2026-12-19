cask "markdown-viewer" do
  version "0.3.0"
  sha256 "4b64d4c957909ce961e33039212fc8125e5264f069d852a83faaa33fede2a96f"

  url "https://github.com/sebastianwessel/markdown-viewer/releases/download/v#{version}/MarkdownViewer-macOS-arm64.zip"
  name "Markdown Viewer"
  desc "Read Markdown documentation and review Git changes"
  homepage "https://github.com/sebastianwessel/markdown-viewer"

  depends_on macos: :sonoma
  depends_on arch: :arm64

  app "Markdown Viewer.app"

  caveats <<~EOS
    This build is ad-hoc signed and lacks Apple notarization. macOS may block it.
    For updates, quit Markdown Viewer and run brew upgrade --cask sebastianwessel/markdown-viewer/markdown-viewer.
  EOS
end
