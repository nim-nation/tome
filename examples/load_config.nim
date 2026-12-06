import std/syncio
import tome

type
  Server = object
    host*: string = "127.0.0.1"
    port*: int = 8080
  Config = object
    server*: Server
    debug*: bool = false

deriveToml(Config)

case decodeTomlFile[Config]("examples/config.toml")
of Ok(c):
  echo c.server.host, ":", c.server.port, " debug=", c.debug
of Err(e):
  echo $e
  quit 1