.PHONY: macos
macos:
	xcodegen generate --spec project-macos.yml
	xcodebuild -project AfarMac.xcodeproj -scheme AfarMac -configuration Debug \
		-destination "platform=macOS,arch=$$(uname -m)" -derivedDataPath DerivedData build
	open "DerivedData/Build/Products/Debug/Afar.app"
