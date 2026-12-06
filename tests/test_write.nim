import std/[syncio, assertions, result, strutils]
import lattice
import tome

template check(cond: bool; what: string) =
  if not cond:
    echo "FAIL: ", what
    quit 1

case parseTomlFile("tests/fixtures/sample.toml")
of Ok(original):
  case renderToml(original)
  of Ok(text):
    check text.contains("[[products]]"), "array of tables header"
    check text.contains("[owner.address]"), "nested header"
    case parseToml(text)
    of Ok(again):
      check original == again, "round-trip structural equality"
    of Err(e):
      echo "reparse failed: ", $e, "\n", text
      quit 1
  of Err(e):
    echo "render failed: ", $e
    quit 1
of Err(e):
  echo "parse failed: ", $e
  quit 1

type
  Owner = object
    name*: string
    city*: string = "unknown"
  Product = object
    name*: string
    price*: int
  Doc = object
    title*: string
    enabled*: bool
    owner*: Owner
    products*: seq[Product]

let doc = Doc(title: "demo", enabled: true,
              owner: Owner(name: "Ada"), products: @[
                Product(name: "A", price: 1),
                Product(name: "B", price: 2)])
case encodeToml(doc)
of Ok(text):
  case decodeToml[Doc](text)
  of Ok(back):
    check back.title == "demo", "encode title"
    check back.owner.name == "Ada", "encode owner"
    check back.owner.city == "unknown", "encode default"
    check back.products.len == 2, "encode products"
    check back.products[1].name == "B", "encode product 1"
  of Err(e):
    echo "decode failed: ", $e, "\n", text
    quit 1
of Err(e):
  echo "encode failed: ", $e
  quit 1

let b = initValueBuilder()
b.objectStart()
field(b, "nil"):
  b.putNull()
b.objectEnd()
case renderToml(b.finish())
of Ok(_): echo "FAIL: rendered null in TOML"; quit 1
of Err(_): discard

echo "tome write ok"