# Flash port. See flash/README.md.
.PHONY: bootstrap flash flash-run flash-test

bootstrap:
	scripts/flash/bootstrap.sh

flash:
	scripts/flash/build.sh
	$(if $(GAMEDATA),scripts/flash/gamedata.sh "$(GAMEDATA)")

flash-run:
	scripts/flash/run.sh build/flash/out/isle.swf

flash-test:
	scripts/flash/run.sh --headless --timeout 120 --shot build/flash/out/test.png build/flash/out/isle.swf
