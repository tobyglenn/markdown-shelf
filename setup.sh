#!/bin/bash

# Markdown Shelf Development Environment Setup Script
# This script automates the setup process for developers

set -e  # Exit on error

echo "======================================"
echo "Markdown Shelf Development Setup"
echo "======================================"
echo ""

# Check if we're in the right directory
if [ ! -f "Markdown Shelf.xcodeproj/project.pbxproj" ]; then
    echo "Error: This script must be run from the Markdown Shelf project root directory"
    exit 1
fi

# Step 1: Initialize git submodules
echo "[1/3] Initializing git submodules..."
git submodule update --init --recursive
echo "✓ Submodules initialized"
echo ""

# Step 2: Install Ruby dependencies
echo "[2/3] Installing Ruby dependencies with Bundler..."
if ! command -v bundle &> /dev/null; then
    echo "Error: Bundler is not installed. Please install it with: gem install bundler"
    exit 1
fi
bundle install
echo "✓ Ruby dependencies installed"
echo ""

# Step 3: Install CocoaPods dependencies
echo "[3/3] Installing CocoaPods dependencies..."
bundle exec pod install
echo "✓ CocoaPods dependencies installed"
echo ""

echo "======================================"
echo "✓ Setup complete!"
echo "======================================"
echo ""
echo "Next steps:"
echo "  1. Open \"Markdown Shelf.xcworkspace\" in Xcode"
echo "  2. Select the Markdown Shelf scheme"
echo "  3. Build and run (Cmd+R)"
echo ""
echo "To run tests:"
echo "  xcodebuild test -workspace \"Markdown Shelf.xcworkspace\" -scheme MarkdownShelf"
echo ""
