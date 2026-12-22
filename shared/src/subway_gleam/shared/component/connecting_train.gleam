import gleam/bool
import gleam/dynamic/decode
import gleam/json.{type Json}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import gleam/time/timestamp.{type Timestamp}
import lustre/attribute
import lustre/element.{type Element}
import lustre/element/html
import subway_gleam/shared/util

import subway_gleam/gtfs/rt
import subway_gleam/gtfs/st
import subway_gleam/shared/component/arrival_time
import subway_gleam/shared/component/route_bullet.{
  type RouteBullet, route_bullet,
}
import subway_gleam/shared/util/time.{type Time}
import subway_gleam/shared/util/timestamp_json

pub type ConnectingTrain {
  ConnectingTrain(
    trip_id: rt.TripId,
    train_url: String,
    route: RouteBullet,
    departing_stop: Option(ConnectingStop),
    arriving_stop: Option(ConnectingStop),
  )
}

pub fn decoder() -> decode.Decoder(ConnectingTrain) {
  use trip_id <- decode.field("trip_id", decode.string |> decode.map(rt.TripId))
  use train_url <- decode.field("train_url", decode.string)
  use route <- decode.field("route", route_bullet.decoder())
  use departing_stop <- decode.field(
    "departing_stop",
    decode.optional(connecting_stop_decoder()),
  )
  use arriving_stop <- decode.field(
    "arriving_stop",
    decode.optional(connecting_stop_decoder()),
  )

  ConnectingTrain(trip_id:, train_url:, route:, departing_stop:, arriving_stop:)
  |> decode.success
}

pub fn to_json(connecting_train: ConnectingTrain) -> Json {
  let ConnectingTrain(
    trip_id:,
    train_url:,
    route:,
    departing_stop:,
    arriving_stop:,
  ) = connecting_train

  json.object([
    #("trip_id", json.string(rt.trip_id_to_string(trip_id))),
    #("train_url", json.string(train_url)),
    #("route", route_bullet.to_json(route)),
    #("departing_stop", json.nullable(departing_stop, connecting_stop_to_json)),
    #("arriving_stop", json.nullable(arriving_stop, connecting_stop_to_json)),
  ])
}

pub type ConnectingStop {
  ConnectingStop(
    id: st.StopId,
    direction: st.Direction,
    name: Result(String, Nil),
    time: Timestamp,
  )
}

fn connecting_stop_decoder() -> decode.Decoder(ConnectingStop) {
  use #(id, direction) <- decode.field(
    "id",
    decode.string
      |> decode.then(fn(id) {
        case st.parse_stop_id(id) {
          Ok(#(id, Some(direction))) -> decode.success(#(id, direction))
          Ok(#(_, None)) | Error(Nil) ->
            decode.failure(
              #(st.StopId(""), st.North),
              expected: "#(StopId, Direction)",
            )
        }
      }),
  )
  use name <- decode.field(
    "name",
    decode.optional(decode.string) |> decode.map(option.to_result(_, Nil)),
  )
  use time <- decode.field("time", timestamp_json.decoder())
  decode.success(ConnectingStop(id:, direction:, name:, time:))
}

fn connecting_stop_to_json(connecting_stop: ConnectingStop) -> Json {
  let ConnectingStop(id:, direction:, name:, time:) = connecting_stop
  json.object([
    #("id", json.string(st.stop_id_to_string(id, Some(direction)))),
    #("name", json.nullable(option.from_result(name), of: json.string)),
    #("time", timestamp_json.to_json(time)),
  ])
}

fn list_to_string(connecting_trains: List(ConnectingTrain)) -> String {
  connecting_trains |> list.map(to_string) |> string.join(with: ";")
}

pub fn to_string(connection: ConnectingTrain) -> String {
  parts_to_string(
    trip_id: connection.trip_id,
    departing: connection.departing_stop |> option.map(fn(s) { s.id }),
    arriving: connection.arriving_stop |> option.map(fn(s) { s.id }),
  )
}

pub fn parts_to_string(
  trip_id trip_id: rt.TripId,
  departing departing_stop: Option(st.StopId),
  arriving arriving_stop: Option(st.StopId),
) -> String {
  let trip_id = rt.trip_id_to_string(trip_id)
  let departing_id = case departing_stop {
    Some(st.StopId(id)) -> id
    None -> ""
  }
  let arriving_id = case arriving_stop {
    Some(st.StopId(id)) -> id
    None -> ""
  }
  trip_id <> ":" <> departing_id <> "-" <> arriving_id
}

pub fn list(
  connecting_trains: List(ConnectingTrain),
  current_time: Time,
) -> Element(a) {
  case connecting_trains {
    [] -> element.none()
    _ ->
      html.aside([attribute.id("connecting-trains")], [
        html.h2([], [html.text("Transfers")]),
        html.ol(
          [attribute.class("connecting-trains-list")],
          list.filter_map(connecting_trains, li(_, current_time)),
        ),
        html.form(
          [
            attribute.class("clear-transfers-form"),
            attribute.action("./"),
            attribute.method("get"),
          ],
          [
            html.button([], [html.text("Clear transfers")]),
            html.a(
              [
                attribute.class("expand-link"),
                attribute.href("/trip/" <> list_to_string(connecting_trains)),
              ],
              [html.text("Expand (experimental)")],
            ),
          ],
        ),
      ])
  }
}

fn li(
  connecting_train: ConnectingTrain,
  current_time: Time,
) -> Result(Element(a), Nil) {
  let ConnectingTrain(
    trip_id: _,
    train_url:,
    route:,
    departing_stop:,
    arriving_stop:,
  ) = connecting_train

  // Filter to not show transfers that have finished.
  let is_finished = case arriving_stop {
    Some(arriving_stop) -> {
      let dt = arriving_stop.time |> util.min_from(current_time.timestamp)
      dt < 0
    }
    // If the destination hasn't been chosen, the transfer isn't finished.
    None -> False
  }
  use <- bool.guard(when: is_finished, return: Error(Nil))
  // Ensure that there's no nothing transfers
  use <- bool.guard(
    when: option.is_none(departing_stop) && option.is_none(arriving_stop),
    return: Error(Nil),
  )

  html.li([], [
    html.a([attribute.href(train_url)], [
      route_bullet(route),
      html.span([attribute.class("lines")], [
        case departing_stop {
          Some(ConnectingStop(id: _, direction: _, name:, time:)) ->
            html.span([], case time |> util.min_from(current_time.timestamp) {
              dt if dt < 0 -> [
                // Already departed
                html.span([attribute.class("description")], [
                  html.text("Departed: " <> result.unwrap(name, "unknown stop")),
                ]),
              ]
              _ -> [
                // Departing in future
                html.span([attribute.class("description")], [
                  html.text(
                    "Departing: " <> result.unwrap(name, "unknown stop"),
                  ),
                ]),
                arrival_time.arrival_time(time, current_time),
              ]
            })
          None -> element.none()
        },
        case arriving_stop {
          Some(ConnectingStop(id: _, direction: _, name:, time:)) ->
            html.span([], [
              html.span([attribute.class("description")], [
                html.text("Arriving: " <> result.unwrap(name, "unknown stop")),
              ]),
              arrival_time.arrival_time(time, current_time),
            ])
          None -> element.none()
        },
      ]),
    ]),
  ])
  |> Ok
}
