import gleam/dict
import gleam/list
import gleam/option
import gleam/pair
import gleam/result
import gleam/time/timestamp
import gleam/uri
import lustre/attribute
import lustre/element/html
import wisp

import subway_gleam/gtfs/rt
import subway_gleam/gtfs/st
import subway_gleam/gtfs/st/route
import subway_gleam/server/connecting_trains
import subway_gleam/server/hydration_scripts.{hydration_scripts}
import subway_gleam/server/lustre_middleware.{Document, try_lustre_res}
import subway_gleam/server/state
import subway_gleam/server/state/gtfs_store
import subway_gleam/server/stop
import subway_gleam/server/time_zone
import subway_gleam/shared/component/connecting_train
import subway_gleam/shared/component/route_bullet
import subway_gleam/shared/component/stop.{type Stop, Stop} as _
import subway_gleam/shared/route/train
import subway_gleam/shared/util/live_status
import subway_gleam/shared/util/time

pub fn train(
  req: wisp.Request,
  state: state.State,
  trip_id: String,
) -> wisp.Response {
  use req <- try_lustre_res(req)

  case model(state, trip_id, req.query) {
    Ok(model) -> {
      let head = [
        html.title([], model.route.text <> " to " <> model.headsign),
        hydration_scripts("train", train.model_to_json(model)),
      ]
      let body = [
        html.div([attribute.id("app")], [
          train.view(model),
        ]),
      ]

      Ok(#(Document(head:, body:), wisp.response(200)))
    }
    Error(CouldNotFindTrain(trip_id:)) ->
      Error(error_could_not_find_train(trip_id))
  }
}

pub fn model(
  state: state.State,
  trip_id: String,
  query: option.Option(String),
) -> Result(train.Model, Error) {
  // TODO: make this a function?
  let query =
    query
    |> option.to_result(Nil)
    |> result.try(uri.parse_query)
    |> result.unwrap(or: [])
  let highlighted_stop =
    query
    |> list.key_find("stop_id")
    |> result.try(st.parse_stop_id)
    |> result.map(pair.first)
    |> option.from_result
  let connecting_trains = connecting_trains.from_query_params(query, state)

  let data = state.fetch_gtfs(state)

  let trip_id = rt.TripId(trip_id)
  let trip =
    gtfs_store.trip(data, for: trip_id)
    |> result.replace_error(
      CouldNotFindTrain(trip_id: rt.trip_id_to_string(trip_id)),
    )
  use #(trip, stops) <- result.try(trip)

  // TODO: use default route bullet instead of panicking
  let assert Ok(route) = trip.route |> route.parse
  let route =
    state.schedule |> st.route_data(route) |> route_bullet.from_route_data

  let headsign =
    {
      use shape_id <- result.try(rt.parse_shape_id(from: trip.id))
      case dict.get(state.schedule.trips.headsigns, shape_id) {
        Ok(headsign) -> Ok(headsign)
        Error(Nil) -> {
          // If the headsign isn't in the ST, take the name of the last stop in
          // the trip
          use last_stop <- result.try(list.last(stops))
          use last_stop <- result.map(dict.get(
            state.schedule.stations,
            last_stop.stop_id,
          ))
          last_stop.name
        }
      }
    }
    |> result.unwrap(or: "")

  let stops =
    stop_lis(stops, state, trip_id, connecting_trains)
    |> list.map(fn(stop) {
      // Add highlight to correct stop
      let highlighted = case highlighted_stop {
        option.Some(id) if stop.id == id -> True
        _ -> False
      }
      Stop(..stop, highlighted:)
    })

  let cur_time = time_zone.now(state.tz_db)
  let last_updated =
    gtfs_store.last_updated(data)
    |> result.unwrap(or: timestamp.unix_epoch)
  let last_updated =
    time.Time(
      last_updated,
      state.tz_db |> time_zone.new_york_offset(last_updated),
    )

  Ok(train.Model(
    last_updated:,
    route:,
    headsign:,
    stops:,
    connecting_trains:,
    event_source: live_status.Unavailable,
    cur_time: cur_time,
  ))
}

pub type Error {
  CouldNotFindTrain(trip_id: String)
}

fn error_could_not_find_train(
  trip_id: String,
) -> #(lustre_middleware.LustreRes(d), wisp.Response) {
  #(
    Document(head: [html.title([], "Error: Could not find train")], body: [
      html.p([], [
        html.text("Could not find train with trip id of " <> trip_id),
      ]),
    ]),
    wisp.response(404),
  )
}

fn stop_lis(
  stops: List(rt.TrainStopping),
  state: state.State,
  trip_id: rt.TripId,
  connecting_trains: List(connecting_train.ConnectingTrain),
) -> List(Stop) {
  stop_lis_loop(
    [],
    list.reverse(stops),
    False,
    state,
    trip_id,
    connecting_trains,
  )
}

fn stop_lis_loop(
  acc_lis: List(Stop),
  stops: List(rt.TrainStopping),
  before_connection: Bool,
  state: state.State,
  trip_id: rt.TripId,
  connecting_trains: List(connecting_train.ConnectingTrain),
) -> List(Stop) {
  case stops {
    [] -> acc_lis
    [arrival, ..stops] -> {
      let matches_connection = case list.last(connecting_trains) {
        Ok(connecting_train.ConnectingTrain(
          departing_stop: option.Some(connecting_train.ConnectingStop(id:, ..)),
          ..,
        )) -> id == arrival.stop_id
        _ -> False
      }

      let acc_lis = case dict.get(state.schedule.stations, arrival.stop_id) {
        Ok(stop) -> [
          stop.li(
            stop,
            arrival.time,
            trip_id,
            state.schedule,
            connecting_trains,
            before_connection,
          ),
          ..acc_lis
        ]
        Error(Nil) -> {
          // If the stop doesn't exist in the stops.txt, it's an internal timepoint
          // and can be ignored.
          // See <https://groups.google.com/g/mtadeveloperresources/c/fdlP92IKmF8>
          acc_lis
        }
      }

      stop_lis_loop(
        acc_lis,
        stops,
        // If already before the connection, it will always continue to be
        // before (we're iterating in reverse).
        // If matching, then it starts being before the connection.
        before_connection || matches_connection,
        state,
        trip_id,
        connecting_trains,
      )
    }
  }
}
