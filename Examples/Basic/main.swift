import DogStatsdClient
import Metrics

let dogStatsdClient = try DogStatsdClient(
    host: "127.0.0.1",
    port: 8125,
    defaultTags: [("env", "dev")],
    containerID: "local"
)
MetricsSystem.bootstrap(dogStatsdClient)

let counter = Counter(label: "requests", dimensions: [("service", "api")])
counter.increment()
