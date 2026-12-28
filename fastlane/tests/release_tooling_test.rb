# frozen_string_literal: true

# Run with: ruby fastlane/tests/release_tooling_test.rb
require "minitest/autorun"
require "tmpdir"
require "fileutils"
require_relative "../release_notes"
require_relative "../appcast"
require_relative "../version_bump"

class ReleaseNotesHtmlTest < Minitest::Test
  NOTES = <<~MD
    ## What's Changed

    ### Features

    * Add updater by @someone in https://github.com/o/r/pull/12
      Updates itself with `Sparkle`. **Nothing** installs unasked.

    ### Bugfixes

    - Fix <thing> by @other in https://github.com/o/r/pull/13

    **Full Changelog**: https://github.com/o/r/compare/v1.4.0...v1.5.0
  MD

  def html
    @html ||= ReleaseNotes.to_html(NOTES, "1.5.0")
  end

  def test_closes_every_list_item_and_list
    assert_equal html.scan("<li>").size, html.scan("</li>").size
    assert_equal html.scan("<ul>").size, html.scan("</ul>").size
    assert_equal 2, html.scan("<ul>").size
  end

  def test_continuation_line_stays_in_its_item_with_inline_markup
    assert_includes html, "<br>Updates itself with <code>Sparkle</code>. <strong>Nothing</strong> installs unasked.</li>"
  end

  def test_escapes_markup_from_pr_titles
    assert_includes html, "Fix &lt;thing&gt; by @other"
    refute_includes html, "<thing>"
  end

  def test_links_bare_urls_and_renders_the_footer
    assert_includes html, '<a href="https://github.com/o/r/compare/v1.4.0...v1.5.0">'
    assert_includes html, "<p><strong>Full Changelog</strong>: "
  end
end

class ReleaseNotesInternalTest < Minitest::Test
  BODY = <<~MD
    ## What's Changed
    * Add search by @a in https://github.com/o/r/pull/1
    * Update README by @a in https://github.com/o/r/pull/2
    * Bump version to 1.5.0 by @a in https://github.com/o/r/pull/3

    **Full Changelog**: https://github.com/o/r/compare/v1.4.0...v1.5.0
  MD

  ANSWER = <<~JSON
    {"1": {"category": "feature", "summary": "Search the menu."},
     "2": {"category": "internal", "summary": ""},
     "3": {"category": "internal", "summary": ""}}
  JSON

  def generated = ReleaseNotes.parse_generated(BODY)
  def classification = ReleaseNotes.parse_classification(ANSWER)

  def test_internal_pull_requests_are_left_out
    notes = ReleaseNotes.render(generated, classification)

    assert_includes notes, "Add search"
    refute_includes notes, "README"
    refute_includes notes, "Bump version"
    assert_includes notes, "**Full Changelog**"
  end

  def test_internal_pull_requests_need_no_summary
    assert_empty ReleaseNotes.problems(generated, classification)
  end
end

class ReleaseNotesPromptTest < Minitest::Test
  def test_the_filing_does_not_decide_the_category
    prompt = ReleaseNotes.build_prompt([{ "number" => 1, "title" => "Add search", "body" => "", "labels" => [] }])

    assert_includes prompt, "Judge by what the user gets, not by how the pull request was filed"
  end
end

class VersionBumpTest < Minitest::Test
  def setup
    @dir = Dir.mktmpdir("version-bump")
    @remote = File.join(@dir, "remote.git")
    @root = File.join(@dir, "checkout")
    system("git", "init", "-q", "--bare", "-b", "main", @remote, exception: true)
    system("git", "clone", "-q", @remote, @root, exception: true, err: File::NULL)
    git("config", "user.email", "test@example.com")
    git("config", "user.name", "Test")
    git("config", "commit.gpgsign", "false")
    write_version("1.0.0")
    write("README.md", "readme")
    git("add", ".")
    git("commit", "-q", "-m", "Initial")
    git("push", "-q", "origin", "HEAD:main")
  end

  def teardown = FileUtils.remove_entry(@dir)

  def git(*args) = VersionBump.git(@root, *args)

  def write(path, contents)
    file = File.join(@root, path)
    FileUtils.mkdir_p(File.dirname(file))
    File.write(file, contents)
  end

  def write_version(version)
    VersionBump::FILES.each { |file| write(file, "MARKETING_VERSION = #{version};\n") }
  end

  def head = git("rev-parse", "HEAD")

  def remote_head = VersionBump.git(@remote, "rev-parse", "main")

  def test_commits_and_pushes_only_the_version_files
    write_version("1.1.0")
    write("README.md", "unrelated edit")
    git("add", "README.md")

    assert VersionBump.due?(@root, version: "1.1.0", target: head)
    sha = VersionBump.commit_and_push(@root, "1.1.0")

    assert_equal sha, remote_head
    assert_equal VersionBump::FILES.sort, git("show", "--format=", "--name-only", sha).split("\n").sort
    assert_equal "M  README.md", git("status", "--porcelain")
  end

  def test_nothing_is_due_without_a_bump
    refute VersionBump.due?(@root, version: "1.0.0", target: head)
  end

  def test_nothing_is_due_for_another_version_or_target
    write_version("1.1.0")

    refute VersionBump.due?(@root, version: "1.2.0", target: head)
    refute VersionBump.due?(@root, version: "1.1.0", target: "0" * 40)
  end

  def test_ready_only_with_clean_version_files
    VersionBump.ensure_ready(@root)
    write_version("1.1.0")

    assert_raises(VersionBump::Error) { VersionBump.ensure_ready(@root) }
  end

  def test_not_ready_on_a_detached_head
    git("checkout", "-q", "--detach")

    assert_raises(VersionBump::Error) { VersionBump.ensure_ready(@root) }
  end

  def test_not_ready_and_not_pushed_when_the_branch_is_behind
    git("commit", "-q", "--allow-empty", "-m", "Merged elsewhere")
    git("push", "-q", "origin", "HEAD:main")
    git("reset", "-q", "--hard", "HEAD~1")
    ahead = remote_head

    assert_raises(VersionBump::Error) { VersionBump.ensure_ready(@root) }
    write_version("1.1.0")
    error = assert_raises(VersionBump::Error) { VersionBump.commit_and_push(@root, "1.1.0") }

    assert_includes error.message, "release/1.1.0"
    assert_equal ahead, remote_head
  end
end

class AppcastTest < Minitest::Test
  PREFIX = "https://github.com/o/r/releases/download/"

  def rewrite(contents)
    Appcast.point_enclosures_at_release_tags(contents, url_prefix: PREFIX, zip_name: "SimulatorManager",
                                                       tag_for: ->(version) { "v#{version}" })
  end

  def test_each_archive_gets_its_own_tag
    out = rewrite(%(<enclosure url="#{PREFIX}SimulatorManager-1.4.0.zip"/><enclosure url="#{PREFIX}SimulatorManager-1.5.0-beta1.zip"/>))

    assert_includes out, %(url="#{PREFIX}v1.4.0/SimulatorManager-1.4.0.zip")
    assert_includes out, %(url="#{PREFIX}v1.5.0-beta1/SimulatorManager-1.5.0-beta1.zip")
  end

  def test_rewritten_urls_are_not_rewritten_again
    once = rewrite(%(<enclosure url="#{PREFIX}SimulatorManager-1.5.0.zip"/>))

    assert_equal once, rewrite(once)
  end

  def test_enclosure_url_matches_the_rewrite
    out = rewrite(%(<enclosure url="#{PREFIX}SimulatorManager-1.5.0.zip"/>))

    assert_includes out, Appcast.enclosure_url(url_prefix: PREFIX, tag: "v1.5.0", zip_file_name: "SimulatorManager-1.5.0.zip")
  end
end
