import gleam/dict
import gleam/list
import gleam/option.{type Option}
import gleam/result
import gleam/time/timestamp
import lustre/attribute
import lustre/element/html
import subway_gleam/server/stop
import wisp

import subway_gleam/gtfs/rt
import subway_gleam/gtfs/st
import subway_gleam/server/arrival
import subway_gleam/server/connecting_trains
import subway_gleam/server/hydration_scripts
import subway_gleam/server/log
import subway_gleam/server/lustre_middleware.{Document, try_lustre_res}
import subway_gleam/server/state
import subway_gleam/server/state/gtfs_store
import subway_gleam/server/time_zone
import subway_gleam/shared/component/connecting_train
import subway_gleam/shared/component/stop.{type Stop, Stop} as _
import subway_gleam/shared/route/trip.{type Model, Model}
import subway_gleam/shared/util/live_status
import subway_gleam/shared/util/time

pub fn trip(
  req: wisp.Request,
  state: state.State,
  trip_str: String,
) -> wisp.Response {
  use <- log.time("trip route")
  use _req <- try_lustre_res(req)

  case model(state, trip_str) {
    Ok(model) -> {
      use <- log.time("stop route post-model")

      let head = [
        html.title([], "Your Trip"),
        hydration_scripts.hydration_scripts("trip", trip.model_to_json(model)),
      ]
      let body = [html.div([attribute.id("app")], [trip.view(model)])]

      Ok(#(Document(head:, body:), wisp.response(200)))
    }
    Error(Nil) -> panic as "unreachable"
  }
}

pub fn model(state: state.State, trip_str: String) -> Result(Model, Nil) {
  let data = gtfs_store.get(state.gtfs_store)
  let last_updated =
    gtfs_store.last_updated(data) |> result.unwrap(or: timestamp.unix_epoch)
  let last_updated =
    time.Time(
      last_updated,
      state.tz_db |> time_zone.new_york_offset(at: last_updated),
    )
  let current_time = time_zone.now(state.tz_db)

  let connections = connecting_trains.from_str(trip_str, state)
  let layout = layout(connections, [], [], state.schedule, data)

  Model(
    layout:,
    last_updated:,
    current_time:,
    event_source: live_status.Unavailable,
  )
  |> Ok
}

fn layout(
  connections: List(connecting_train.ConnectingTrain),
  acc_rows: List(List(trip.Widget)),
  prev_row: List(trip.Widget),
  schedule: st.Schedule,
  data: gtfs_store.Data,
) -> trip.Layout {
  case connections {
    [] -> {
      let rows = case prev_row {
        [] -> acc_rows
        [widget] -> [[widget, trip.EmptyWidget], ..acc_rows]
        _ -> [prev_row, ..acc_rows]
      }
      trip.Layout(rows: list.reverse(rows))
    }
    [connection, ..connections] -> {
      let connecting_train.ConnectingTrain(
        trip_id:,
        train_url: _,
        route: _,
        departing_stop:,
        arriving_stop:,
      ) = connection

      let train = train_widget(connection, data, schedule)
      let departing_station =
        stop_widget(departing_stop, trip.Depart, trip_id, schedule, data)
      let arriving_station =
        stop_widget(arriving_stop, trip.Arrive, trip_id, schedule, data)

      let departing_row = case prev_row, departing_station {
        [], option.Some(widget) -> [trip.EmptyWidget, widget]
        _, option.Some(widget) -> list.append(prev_row, [widget])
        _, option.None -> prev_row
      }
      let acc_rows = case departing_row {
        [] -> [[train], ..acc_rows]
        departing_row -> [[train], departing_row, ..acc_rows]
      }
      let prev_row = case arriving_station {
        option.Some(widget) -> [widget]
        option.None -> []
      }

      layout(connections, acc_rows, prev_row, schedule, data)
    }
  }
}

fn train_widget(
  connection: connecting_train.ConnectingTrain,
  data: gtfs_store.Data,
  schedule: st.Schedule,
) -> trip.Widget {
  let connecting_train.ConnectingTrain(
    trip_id:,
    train_url:,
    route:,
    departing_stop:,
    arriving_stop:,
  ) = connection

  let stops = case gtfs_store.trip(data, for: trip_id) {
    Ok(#(_, stops)) ->
      map_connecting_trip(
        stops,
        departing_stop |> option.map(fn(stop) { stop.id }),
        arriving_stop |> option.map(fn(stop) { stop.id }),
        trip_id,
        schedule,
      )
    // TODO: is this the correct error case?
    Error(Nil) -> []
  }

  // TODO: make this a function?
  let headsign =
    option.from_result({
      use shape_id <- result.try(rt.parse_shape_id(trip_id))
      dict.get(schedule.trips.headsigns, shape_id)
    })
    |> option.lazy_or(fn() {
      list.last(stops)
      |> result.map(fn(stop) { stop.name })
      |> option.from_result
    })

  // Stop showing stops after the arriving station
  let stops = case arriving_stop {
    option.Some(arriving_stop) -> filter_trip_stops(stops, [], arriving_stop)
    option.None -> stops
  }

  trip.Train(id: trip_id, url: train_url, route:, headsign:, stops:)
  |> trip.TrainWidget
}

fn map_connecting_trip(
  stops: List(rt.TrainStopping),
  departing_station: Option(st.StopId),
  arriving_station: Option(st.StopId),
  trip_id: rt.TripId,
  schedule: st.Schedule,
) -> List(Stop) {
  // Take all stops before the arriving station
  let #(stops, _) =
    list.split_while(stops, fn(stop) {
      option.Some(stop.stop_id) != arriving_station
    })

  list.filter_map(stops, fn(stop) {
    result.map(schedule.stations |> dict.get(stop.stop_id), fn(station) {
      let highlighted = case departing_station, arriving_station {
        option.Some(id), _ if id == stop.stop_id -> True
        _, option.Some(id) if id == stop.stop_id -> True
        _, _ -> False
      }
      Stop(
        ..stop.li(
          station,
          stop.time,
          trip_id,
          schedule,
          // TODO: connecting trains
          [],
          // TODO: before connection
          False,
        ),
        highlighted:,
      )
    })
  })
}

fn filter_trip_stops(
  stops: List(Stop),
  acc_stops: List(Stop),
  arriving_stop: connecting_train.ConnectingStop,
) -> List(Stop) {
  case stops {
    [] -> list.reverse(acc_stops)
    [stop, ..stops] -> {
      case stop.id == arriving_stop.id {
        True -> list.reverse([stop, ..acc_stops])
        False -> filter_trip_stops(stops, [stop, ..acc_stops], arriving_stop)
      }
    }
  }
}

fn stop_widget(
  departing_stop: Option(connecting_train.ConnectingStop),
  direction: trip.StationDescription,
  trip_id: rt.TripId,
  schedule: st.Schedule,
  data: gtfs_store.Data,
) -> Option(trip.Widget) {
  departing_stop
  |> option.map(map_connecting_stop(_, trip_id, schedule, data, direction))
  |> option.map(trip.StationWidget(station: _, train_id: trip_id))
}

fn map_connecting_stop(
  stop: connecting_train.ConnectingStop,
  trip_id: rt.TripId,
  schedule: st.Schedule,
  data: gtfs_store.Data,
  description: trip.StationDescription,
) -> trip.Station {
  let connecting_train.ConnectingStop(id:, name:, time:) = stop
  let arrivals =
    data
    |> gtfs_store.arrivals(id)
    |> result.unwrap(or: [])
    |> list.sort(by: fn(a, b) { timestamp.compare(a.1.time, b.1.time) })

  // Take just `num` trains before and after the current one
  let num = 3
  let #(before, after) =
    arrivals
    |> list.split_while(satisfying: fn(arrival) {
      let #(trip, _) = arrival
      trip.id != trip_id
    })
  let #(_, before) = list.split(before, at: list.length(before) - num)
  // +1 because it includes the current train
  let #(after, _) = list.split(after, at: num + 1)
  let arrivals = list.append(before, after)

  let arrivals =
    arrivals
    |> list.map(arrival.arrival(
      _,
      schedule,
      gtfs_store.final_stop(data, _),
      // TODO: connecting trains
      [],
    ))
  trip.Station(
    id:,
    name: option.from_result(name),
    arrivals:,
    time:,
    description:,
  )
}
