use serde_json::Value;
use std::{collections::BTreeMap, future::Future, time::Duration};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::{TcpListener, TcpStream},
    task::JoinHandle,
};

pub struct Task(Option<JoinHandle<()>>);
impl Task {
    pub fn spawn(future: impl Future<Output = ()> + Send + 'static) -> Self {
        Self(Some(tokio::spawn(future)))
    }
    pub async fn finish(mut self) {
        let result = tokio::time::timeout(Duration::from_secs(10), self.0.as_mut().unwrap()).await;
        if result.is_err() {
            let task = self.0.take().unwrap();
            task.abort();
            let _ = task.await;
            panic!("fixture did not complete");
        }
        self.0.take();
        result.unwrap().expect("fixture assertions passed");
    }
}
impl Drop for Task {
    fn drop(&mut self) {
        if let Some(task) = &self.0 {
            task.abort();
        }
    }
}

pub struct Request {
    pub method: String,
    pub path: String,
    pub headers: BTreeMap<String, String>,
    pub body: Value,
}
pub async fn read_request(socket: &mut TcpStream) -> Request {
    let mut bytes = Vec::new();
    let header_end = loop {
        let mut chunk = [0; 4096];
        let count = socket.read(&mut chunk).await.unwrap();
        assert!(count > 0, "complete HTTP request headers");
        bytes.extend_from_slice(&chunk[..count]);
        assert!(bytes.len() <= 256 * 1024);
        if let Some(end) = bytes.windows(4).position(|w| w == b"\r\n\r\n") {
            break end + 4;
        }
    };
    let header = std::str::from_utf8(&bytes[..header_end]).unwrap();
    let mut lines = header.split("\r\n");
    let mut first = lines.next().unwrap().split_whitespace();
    let method = first.next().unwrap().to_owned();
    let path = first.next().unwrap().to_owned();
    let headers: BTreeMap<_, _> = lines
        .filter_map(|line| line.split_once(':'))
        .map(|(key, value)| (key.to_ascii_lowercase(), value.trim().to_owned()))
        .collect();
    let length = headers
        .get("content-length")
        .map_or(0, |value| value.parse::<usize>().unwrap());
    assert!(length <= 256 * 1024);
    while bytes.len() < header_end + length {
        let mut chunk = [0; 4096];
        let count = socket.read(&mut chunk).await.unwrap();
        assert!(count > 0, "complete HTTP request body");
        bytes.extend_from_slice(&chunk[..count]);
    }
    let body = if length == 0 {
        Value::Null
    } else {
        serde_json::from_slice(&bytes[header_end..header_end + length]).unwrap()
    };
    Request {
        method,
        path,
        headers,
        body,
    }
}

pub async fn respond(socket: &mut TcpStream, status: u16, headers: &[(&str, &str)], body: &str) {
    let mut response = format!(
        "HTTP/1.1 {status} Fixture\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n",
        body.len()
    );
    for (key, value) in headers {
        response.push_str(&format!("{key}: {value}\r\n"));
    }
    response.push_str("\r\n");
    response.push_str(body);
    socket.write_all(response.as_bytes()).await.unwrap();
    socket.shutdown().await.unwrap();
}

pub struct Step {
    pub method: &'static str,
    pub path: String,
    pub authorization: Option<&'static str>,
    pub body: Option<Value>,
    pub status: u16,
    pub response: Value,
    pub drop_response: bool,
    pub check: Option<fn(&Value)>,
}
impl Step {
    pub fn new(method: &'static str, path: &str, response: Value) -> Self {
        Self {
            method,
            path: path.to_owned(),
            authorization: None,
            body: None,
            status: 200,
            response,
            drop_response: false,
            check: None,
        }
    }
    pub fn auth(mut self, authorization: &'static str) -> Self {
        self.authorization = Some(authorization);
        self
    }
    pub fn body(mut self, body: Value) -> Self {
        self.body = Some(body);
        self
    }
    pub fn check(mut self, check: fn(&Value)) -> Self {
        self.check = Some(check);
        self
    }
    pub fn status(mut self, status: u16) -> Self {
        self.status = status;
        self
    }
    pub fn dropped(mut self) -> Self {
        self.drop_response = true;
        self
    }
}
pub struct HttpFixture {
    pub base: String,
    pub task: Task,
}
pub async fn http(steps: Vec<Step>) -> HttpFixture {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let base = format!("http://{}/", listener.local_addr().unwrap());
    let task = Task::spawn(async move {
        for step in steps {
            let (mut socket, _) = listener.accept().await.unwrap();
            let request = read_request(&mut socket).await;
            assert_eq!(request.method, step.method);
            assert_eq!(request.path, step.path);
            assert_eq!(
                request.headers.get("authorization").map(String::as_str),
                step.authorization
            );
            if let Some(check) = step.check {
                check(&request.body);
            }
            if let Some(body) = step.body {
                assert_eq!(request.body, body);
            }
            if !step.drop_response {
                respond(&mut socket, step.status, &[], &step.response.to_string()).await;
            }
        }
    });
    HttpFixture { base, task }
}
