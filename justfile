# list available recipes
default:
    @just --list

# build the app
build *args:
    ./scripts/build.sh {{args}}

# install the app
install *args:
    ./scripts/install.sh {{args}}

# run the current build
run:
    ./scripts/run.sh

# run the test suite
test:
    ./scripts/test.sh

# remove current build
clean:
    rm -rf ./build
