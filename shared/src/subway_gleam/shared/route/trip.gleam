import gleam/dynamic/decode
import gleam/float
import gleam/json
import gleam/list
import gleam/option.{type Option}
import gleam/string
import gleam/time/timestamp.{type Timestamp}
import lustre/attribute
import lustre/element.{type Element}
import lustre/element/html
import lustre/element/keyed
import subway_gleam/shared/component/navbar.{navbar}

import subway_gleam/gtfs/rt
import subway_gleam/gtfs/st
import subway_gleam/shared/component/arrival.{type Arrival}
import subway_gleam/shared/component/last_updated
import subway_gleam/shared/component/route_bullet.{
  type RouteBullet, route_bullet,
}
import subway_gleam/shared/component/stop.{type Stop}
import subway_gleam/shared/util/live_status.{type LiveStatus}
import subway_gleam/shared/util/time.{type Time}

pub type Model {
  Model(
    layout: Layout,
    last_updated: Time,
    current_time: Time,
    event_source: LiveStatus,
  )
}

pub fn model_decoder() -> decode.Decoder(Model) {
  use layout <- decode.field("layout", layout_decoder())
  use last_updated <- decode.field("last_updated", time.decoder())
  use current_time <- decode.field("current_time", time.decoder())

  Model(
    layout:,
    last_updated:,
    current_time:,
    event_source: live_status.Unavailable,
  )
  |> decode.success
}

pub fn model_to_json(model: Model) -> json.Json {
  let Model(layout:, last_updated:, current_time:, event_source: _) = model
  json.object([
    #("layout", layout_to_json(layout)),
    #("last_updated", time.to_json(last_updated)),
    #("current_time", time.to_json(current_time)),
  ])
}

pub type Layout {
  Layout(rows: List(List(Widget)))
}

fn layout_decoder() -> decode.Decoder(Layout) {
  use rows <- decode.field("rows", decode.list(decode.list(widget_decoder())))
  decode.success(Layout(rows:))
}

fn layout_to_json(layout: Layout) -> json.Json {
  let Layout(rows:) = layout
  json.object([
    #("rows", json.array(rows, json.array(_, widget_to_json))),
  ])
}

pub type Widget {
  EmptyWidget
  TrainWidget(train: Train)
  StationsWidget(
    stations: List(Station),
    /// Arrivals at any of the stations that are close in time to the transfer
    arrivals: List(Arrival),
    transfer_timing: TransferTiming,
  )
}

const widget_default = EmptyWidget

fn widget_decoder() -> decode.Decoder(Widget) {
  use variant <- decode.field("type", decode.string)
  case variant {
    "empty_widget" -> EmptyWidget |> decode.success
    "train_widget" -> {
      use train <- decode.field("train", train_decoder())
      TrainWidget(train:) |> decode.success
    }
    "station_widget" -> {
      use stations <- decode.field(
        "stations",
        decode.list(of: station_decoder()),
      )
      use arrivals <- decode.field(
        "arrivals",
        decode.list(of: arrival.decoder()),
      )
      use transfer_timing <- decode.field(
        "transfer_timing",
        transfer_timing_decoder(),
      )
      StationsWidget(stations:, arrivals:, transfer_timing:) |> decode.success
    }
    _ -> decode.failure(widget_default, "Widget")
  }
}

fn widget_to_json(widget: Widget) -> json.Json {
  case widget {
    EmptyWidget -> json.object([#("type", json.string("empty_widget"))])
    TrainWidget(train:) ->
      json.object([
        #("type", json.string("train_widget")),
        #("train", train_to_json(train)),
      ])
    StationsWidget(stations:, arrivals:, transfer_timing:) ->
      json.object([
        #("type", json.string("station_widget")),
        #("stations", json.array(stations, of: station_to_json)),
        #("arrivals", json.array(arrivals, of: arrival.to_json)),
        #("transfer_timing", transfer_timing_to_json(transfer_timing)),
      ])
  }
}

pub type TransferTiming {
  OnTime
  Rush
  TooLate
}

fn transfer_timing_decoder() -> decode.Decoder(TransferTiming) {
  use variant <- decode.then(decode.string)
  case variant {
    "on_time" -> decode.success(OnTime)
    "rush" -> decode.success(Rush)
    "too_late" -> decode.success(TooLate)
    _ -> decode.failure(OnTime, "TransferTiming")
  }
}

fn transfer_timing_to_json(transfer_timing: TransferTiming) -> json.Json {
  case transfer_timing {
    OnTime -> json.string("on_time")
    Rush -> json.string("rush")
    TooLate -> json.string("too_late")
  }
}

pub type Train {
  Train(
    id: rt.TripId,
    url: String,
    route: RouteBullet,
    headsign: Option(String),
    stops: List(Stop),
  )
}

fn train_decoder() -> decode.Decoder(Train) {
  use id <- decode.field("id", decode.string |> decode.map(rt.TripId))
  use url <- decode.field("url", decode.string)
  use route <- decode.field("route", route_bullet.decoder())
  use headsign <- decode.field("headsign", decode.optional(decode.string))
  use stops <- decode.field("stops", decode.list(of: stop.decoder()))
  Train(id:, url:, route:, headsign:, stops:) |> decode.success
}

fn train_to_json(train: Train) -> json.Json {
  let Train(id:, url:, route:, headsign:, stops:) = train
  json.object([
    #("id", json.string(rt.trip_id_to_string(id))),
    #("url", json.string(url)),
    #("route", route_bullet.to_json(route)),
    #("headsign", json.nullable(headsign, json.string)),
    #("stops", json.array(stops, of: stop.to_json)),
  ])
}

pub type Station {
  Station(
    id: st.StopId,
    name: Option(String),
    description: StationDescription,
    routes: List(RouteBullet),
    time: Timestamp,
  )
}

fn station_decoder() -> decode.Decoder(Station) {
  use id <- decode.field("id", decode.string |> decode.map(st.StopId))
  use name <- decode.field("name", decode.optional(decode.string))
  use description <- decode.field("description", station_description_decoder())
  use routes <- decode.field("routes", decode.list(of: route_bullet.decoder()))
  use time <- decode.field(
    "time",
    decode.int |> decode.map(timestamp.from_unix_seconds),
  )
  Station(id:, name:, description:, routes:, time:) |> decode.success
}

fn station_to_json(stop: Station) -> json.Json {
  let Station(id: st.StopId(id), name:, description:, routes:, time:) = stop
  json.object([
    #("id", json.string(id)),
    #("name", json.nullable(name, json.string)),
    #("description", station_description_to_json(description)),
    #("routes", json.array(routes, of: route_bullet.to_json)),
    #("time", json.int(timestamp.to_unix_seconds(time) |> float.round)),
  ])
}

pub type StationDescription {
  Arrive
  Depart
}

fn station_description_decoder() -> decode.Decoder(StationDescription) {
  use variant <- decode.then(decode.string)
  case variant {
    "arrive" -> decode.success(Arrive)
    "depart" -> decode.success(Depart)
    _ -> decode.failure(Depart, "StationDescription")
  }
}

fn station_description_to_json(
  station_description: StationDescription,
) -> json.Json {
  case station_description {
    Arrive -> json.string("arrive")
    Depart -> json.string("depart")
  }
}

pub fn view(model: Model) -> Element(msg) {
  let Model(layout:, last_updated:, current_time:, event_source:) = model

  let live_status = case event_source {
    live_status.Connecting(_) -> element.text("Conecting...")
    live_status.Live(_) -> element.text("Live!")
    live_status.Unavailable -> element.text("Live not available.")
  }

  html.div([], [
    // TODO: find a way to link this in the <body>
    html.link([attribute.rel("stylesheet"), attribute.href("/static/trip.css")]),
    html.h1([], [html.text("Your Trip (experimental)")]),
    html.aside([], [
      last_updated.last_updated(at: last_updated, cur_time: current_time),
      html.br([]),
      live_status,
    ]),
    html.main([attribute.id("connecting-trains")], [
      layout_elem(layout, current_time),
    ]),
    navbar(),
  ])
}

fn layout_elem(layout: Layout, current_time: Time) -> Element(msg) {
  let Layout(rows:) = layout
  html.div(
    [attribute.class("layout")],
    list.map(rows, fn(row) {
      keyed.div(
        [attribute.class("row")],
        list.map(row, widget_elem(_, current_time)),
      )
    }),
  )
}

fn widget_elem(widget: Widget, current_time: Time) -> #(String, Element(msg)) {
  case widget {
    EmptyWidget -> #("empty", html.div([], []))
    TrainWidget(train:) -> #(
      "train-" <> rt.trip_id_to_string(train.id),
      train_widget(train, current_time),
    )
    StationsWidget(stations:, arrivals:, transfer_timing:) -> #(
      "stations-"
        <> list.map(stations, fn(station) {
        let st.StopId(id) = station.id
        id
      })
      |> string.join(with: "-"),
      station_widget(stations, arrivals, transfer_timing, current_time),
    )
  }
}

fn station_widget(
  stations: List(Station),
  arrivals: List(Arrival),
  transfer_timing: TransferTiming,
  current_time: Time,
) -> Element(msg) {
  let stations_summary =
    list.map(stations, fn(station) {
      let Station(id: _, name:, description:, routes:, time: _) = station
      html.span([], [
        html.text(
          case description {
            Arrive -> "Arriving"
            Depart -> "Departing"
          }
          <> ": "
          <> name |> option.unwrap(or: "unknown station"),
          // TODO: show time
        ),
        html.span(
          [attribute.class("transfers")],
          list.map(routes, route_bullet),
        ),
      ])
    })
  html.details([attribute.open(True)], [
    html.summary([], stations_summary |> list.intersperse(html.br([]))),
    keyed.ol(
      [
        attribute.class("arrival-list"),
        attribute.class(transfer_timing_to_class(transfer_timing)),
      ],
      list.filter_map(arrivals, arrival.li(_, at: current_time)),
    ),
  ])
}

fn transfer_timing_to_class(transfer_timing: TransferTiming) -> String {
  case transfer_timing {
    OnTime -> "transfer-on-time"
    Rush -> "transfer-rush"
    TooLate -> "transfer-too-late"
  }
}

fn train_widget(train: Train, current_time: Time) -> Element(msg) {
  html.details([attribute.open(True)], [
    html.summary([], [
      route_bullet.route_bullet(train.route),
      train.headsign
        |> option.map(html.text)
        |> option.unwrap(or: element.none()),
    ]),
    keyed.ol(
      [attribute.class("stops-list")],
      list.filter_map(train.stops, stop.li(_, current_time)),
    ),
  ])
}
