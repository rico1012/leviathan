.PHONY: app run test core clean

app:
	./scripts/build.sh release

run: app
	open build/Leviathan.app

test:
	cd core && cargo test -- --test-threads=1

core:
	cd core && MACOSX_DEPLOYMENT_TARGET=14.0 cargo build --release

clean:
	rm -rf build core/target app/.build
