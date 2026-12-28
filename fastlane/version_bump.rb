# frozen_string_literal: true

require "open3"

# Commits and pushes the version bump the release lane makes, so that the release tag contains it.
# Pure Ruby, no fastlane dependency, so it can be tested outside a lane. Errors are raised as
# VersionBump::Error and turned into `UI.user_error!` by the lanes.
module VersionBump
  class Error < StandardError; end

  # Everything the release lane rewrites. Nothing else is ever committed or reverted.
  FILES = [
    "SimulatorManager.xcodeproj/project.pbxproj",
    "Packages/SimulatorCore/Sources/SimulatorMCPServer/SimulatorMCPServer.swift",
    "SimulatorManager/Info.plist",
    "SimulatorManagerTests/Info.plist",
    "SimulatorManagerUITests/Info.plist"
  ].freeze

  module_function

  # Run before the build: the lane later commits (or reverts) whole files, so they must start clean,
  # and the branch must accept a push.
  def ensure_ready(root)
    if pending?(root)
      raise Error, "The version files have uncommitted changes, perhaps left by an earlier run. Finish that release with " \
                   "`bundle exec fastlane mac github_release version:X.Y.Z`, or discard them: git restore #{FILES.join(' ')}"
    end

    git(root, "push", "--dry-run", "origin", "HEAD:refs/heads/#{current_branch(root)}")
  end

  def pending?(root)
    !git(root, "status", "--porcelain", "--", *FILES).empty?
  end

  # Whether there is an uncommitted bump to `version` that belongs in the commit `target` is tagged on.
  def due?(root, version:, target:)
    return false unless pending?(root) && target == git(root, "rev-parse", "HEAD")

    project = File.read(File.join(root, FILES.first), encoding: "UTF-8")
    project.scan(/MARKETING_VERSION = ([^;]+);/).flatten.uniq == [version]
  end

  # Commits only FILES and pushes the current branch. Returns the new commit's SHA.
  def commit_and_push(root, version)
    branch = current_branch(root)
    git(root, "commit", "-m", "Release #{version}: version bump", "--", *FILES)
    begin
      git(root, "push", "origin", "HEAD:refs/heads/#{branch}")
    rescue Error => e
      # Rebasing would put commits into the tag that are not in the built app, hence a branch of its own.
      raise Error, "#{e.message}\nThe version bump is committed locally but could not be pushed to #{branch}. Push it to " \
                   "its own branch (git push origin HEAD:release/#{version}), then run `bundle exec fastlane mac " \
                   "github_release version:#{version}`, followed by generate_appcast, bump_homebrew_cask and " \
                   "publish_appcast. Merge release/#{version} afterwards."
    end

    git(root, "rev-parse", "HEAD")
  end

  def current_branch(root)
    git(root, "symbolic-ref", "--short", "HEAD")
  rescue Error
    raise Error, "The checkout is not on a branch, so the version bump could not be pushed. Switch to one first."
  end

  def git(root, *args)
    stdout, stderr, status = Open3.capture3("git", "-C", root, *args, binmode: true)
    stdout.force_encoding(Encoding::UTF_8)
    stderr.force_encoding(Encoding::UTF_8)
    raise Error, "`git #{args.join(' ')}` failed: #{stderr.strip}" unless status.success?

    stdout.strip
  end
end
