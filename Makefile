# Flash port. See flash/README.md.
.PHONY: bootstrap flash flash-run flash-test flash-release

bootstrap:
	scripts/flash/bootstrap.sh

flash:
	scripts/flash/build.sh
	$(if $(GAMEDATA),scripts/flash/gamedata.sh "$(GAMEDATA)")

# A single SWF with your game files inside, in build/flash/release.
flash-release:
	scripts/flash/build.sh
	$(if $(GAMEDATA),scripts/flash/gamedata.sh "$(GAMEDATA)")
	scripts/flash/build.sh release

flash-run:
	scripts/flash/run.sh build/flash/out/isle.swf

flash-test:
	scripts/flash/run.sh --headless --timeout 120 --shot build/flash/out/test.png build/flash/out/isle.swf

flash-island:
	scripts/flash/island.sh
