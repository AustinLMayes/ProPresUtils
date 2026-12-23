require_relative 'playlist_build'
require_relative 'presentation_macro'

module PresentationCleanup
  module_function

  def run(list)
    docs = list["delete"].select { |doc| PlaylistBuild.presentation(doc) }
    kept = docs & others(list["playlist"])
    list["macros"].each { |name, songs| PresentationMacro.remove(name, songs) }
    list.fetch("backgrounds", {}).each { |file, songs| PresentationMacro.remove_background(file, songs) }
    ProStore.delete(*(docs - kept)) if (docs - kept).any?
    {"macros_removed" => list["macros"], "backgrounds_removed" => list["backgrounds"], "deleted" => docs - kept, "kept" => kept}
  end

  def others(playlist)
    items(ProStore.read("PlaylistLibrary")["playlists"], playlist).filter_map { |item| PlaylistBuild.doc_of(item) }
  end

  def items(nodes, playlist)
    nodes.reject { |node| node.dig("meta", "Kind", "__tag") == "playlist" && node.dig("meta", "name") == playlist }
      .flat_map { |node| [node.dig("meta", "Kind", "item"), *items(node["children"], playlist)].compact }
  end
end
