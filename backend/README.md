# Free4chat

## Environment variables

Available runtime environment variables:

```shell
VIRTUAL_HOST={host passed to the endpoint config, defaults to "localhost" on non-production environments}

USE_TLS={"true" or "false", if set to "true" then https will be used and certificate paths will be required}
KEY_FILE_PATH={path to certificate key file, used when "USE_TLS" is set to true}
CERT_FILE_PATH={path to certificate file, used when "USE_TLS" is set to true}

CLOUDFLARE_REALTIME_APP_ID={Cloudflare Realtime App ID}
CLOUDFLARE_REALTIME_APP_TOKEN={Cloudflare Realtime App token; server-side only}
CLOUDFLARE_TURN_KEY_ID={Cloudflare TURN key ID}
CLOUDFLARE_TURN_API_TOKEN={Cloudflare TURN API token; server-side only}

CLOUDFLARE_REALTIME_CONNECT_TIMEOUT_MS={optional connect timeout; defaults to 3000}
CLOUDFLARE_REALTIME_REQUEST_TIMEOUT_MS={optional request timeout; defaults to 10000}
```

## Run manually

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

Default environmental variables are available in `.env_sample`. Media requires server-side Cloudflare Realtime credentials:

```bash
CLOUDFLARE_REALTIME_APP_ID=<app-id>
CLOUDFLARE_REALTIME_APP_TOKEN=<app-token>
CLOUDFLARE_TURN_KEY_ID=<turn-key-id>
CLOUDFLARE_TURN_API_TOKEN=<turn-api-token>
```

The App and TURN API tokens must remain in the Phoenix environment. They must not be exposed to the frontend. No RTP or TURN ports need to be published from this container.

Alternatively, you can build docker image from source
```bash
$ docker build --build-arg DASHBOARD_AUTH_USERNAME=xxx DASHBOARD_AUTH_PASSWORD=xxx -t free4chat .
```

And start a container with this image:

```bash
$ docker run -p 4000:4000/tcp \
  -e CLOUDFLARE_REALTIME_APP_ID=<app-id> \
  -e CLOUDFLARE_REALTIME_APP_TOKEN=<app-token> \
  -e CLOUDFLARE_TURN_KEY_ID=<turn-key-id> \
  -e CLOUDFLARE_TURN_API_TOKEN=<turn-api-token> \
  free4chat
```

Then go to <http://localhost:4000/>.

## Thanks

The original media backend was derived from Membrane Videoroom. Media now flows directly between browsers and Cloudflare Realtime Raw SFU; Phoenix remains the signaling and room state service.
