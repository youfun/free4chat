# Free4chat

## Environment variables

Available runtime environment variables:

```shell
VIRTUAL_HOST={host passed to the endpoint config, defaults to "localhost" on non-production environments}

USE_TLS={"true" or "false", if set to "true" then https will be used and certificate paths will be required}
KEY_FILE_PATH={path to certificate key file, used when "USE_TLS" is set to true}
CERT_FILE_PATH={path to certificate file, used when "USE_TLS" is set to true}

ICE_PORT_RANGE={UDP port range for ICE host candidates, e.g. 50000-50100. Defaults to ephemeral ports}
```

## Run manually

### Dependencies

#### Mac OS X

```
brew install srtp clang-format ffmpeg
```

#### Ubuntu

```
sudo apt-get install libsrtp2-dev libavcodec-dev libavformat-dev libavutil-dev
```

### To run
First install all dependencies:
```
mix deps.get
```

In order to run, type:

```
mix phx.server 
```

Then go to <http://localhost:4000/>.

## Run with docker

### To run:

**IMPORTANT** If you intend to use TLS remember that setting paths in the `.env` file is not enough. Those paths will be used inside the docker container therefore besides setting env variables you will need to mount those paths to the docker container on your own. You can do it by adding `-v` flag with proper paths to `docker` command.

Default environmental variables are available in `.env` file. ICE host candidates use `ICE_PORT_RANGE` (UDP). You can add this line to `.env` and pass `--env-file .env`, or set it with `-e`:
```bash
ICE_PORT_RANGE=50000-50050
```

To start a container with image from Docker Hub, run
```bash
$ docker run --network=host free4chat:latest
```
or
```bash
$ docker run -p 50000-50050:50000-50050/udp -p 4000:4000/tcp -e ICE_PORT_RANGE=50000-50050 free4chat:latest
```

***NOTE 1*** There might be a problem with running `--network=host` on `macOS`, so the latter command is recommended on that operating system.

***NOTE 2*** Remember to update the range of published ports if setting the `INTEGRATED_TURN_PORT_RANGE` to a value different than in this guide.

Alternatively, you can build docker image from source
```bash
$ docker build --build-arg DASHBOARD_AUTH_USERNAME=xxx DASHBOARD_AUTH_PASSWORD=xxx -t free4chat .
```

And start a container with this image
```bash
$ docker run --network=host free4chat
```
```bash
$ docker run -p 50000-50050:50000-50050/udp -p 4000:4000/tcp -e ICE_PORT_RANGE=50000-50050 free4chat
```

Then go to <http://localhost:4000/>.

## Thanks

Free4chat backend media transport uses [Elixir WebRTC](https://elixir-webrtc.org/).
