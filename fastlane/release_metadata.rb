require "open3"
require "json"

module MiniToolsReleaseMetadata
  def self.source_commit(root:, candidate_commit:, metadata: nil)
    unless /\A[0-9a-f]{40}\z/.match?(candidate_commit.to_s)
      raise ArgumentError, "Candidate commit must be an exact SHA"
    end

    head, status = Open3.capture2e("git", "-C", root, "rev-parse", "HEAD")
    release = JSON.parse(metadata) if metadata
    if release && release.key?("base")
      # Keep the workflow's trusted HEAD. Only the index and worktree carry candidate inputs.
      tree, tree_status = Open3.capture2e("git", "-C", root, "write-tree")
      _, clean = Open3.capture2e("git", "-C", root, "diff", "--quiet", "--")
      unless status.success? && head.strip == release.fetch("base") && tree_status.success? &&
             tree.strip == release.fetch("tree") && clean.success?
        raise ArgumentError, "Signing inputs do not match the candidate tree"
      end
    elsif !status.success? || head.strip != candidate_commit
      raise ArgumentError, "Checkout does not match the candidate commit"
    end

    # Compact candidates can have a synthetic anchor or merge as their parent.
    if release
      unless release.fetch("candidate") == candidate_commit && release.fetch("source").match?(/\A[0-9a-f]{40}\z/)
        raise ArgumentError, "Release metadata does not match the candidate"
      end
      return release.fetch("source")
    end

    # A shallow clone contains the raw parent header, even without the parent object.
    # Revision traversal (HEAD^) and history-aware pretty formats hide that parent.
    commit, status = Open3.capture2e("git", "-C", root, "cat-file", "commit", candidate_commit)
    raise ArgumentError, "Cannot read candidate commit object" unless status.success?

    headers = commit.split("\n\n", 2).first.lines.map(&:chomp)
    parents = headers.grep(/^parent /)
    unless parents.length == 1 && /\Aparent [0-9a-f]{40}\z/.match?(parents.first)
      raise ArgumentError, "Candidate must have exactly one parent"
    end
    parents.first.delete_prefix("parent ")
  end
end
