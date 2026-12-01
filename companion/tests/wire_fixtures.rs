use betterchat_companion::wire::{self, Frame};

fn bytes(hex: &str) -> Vec<u8> {
    let digit = |byte| match byte {
        b'0'..=b'9' => byte - b'0',
        b'a'..=b'f' => byte - b'a' + 10,
        _ => panic!("fixture hex must be lowercase"),
    };
    let mut result = Vec::new();
    for part in hex.split('/') {
        if let Some((byte, count)) = part.split_once('*') {
            assert_eq!(byte.len(), 2, "repeat must name one byte");
            let count = count.parse::<usize>().expect("repeat count");
            assert!((16..=69_633).contains(&count), "bounded fixture repeat");
            let byte = byte.as_bytes();
            result.extend(std::iter::repeat_n(
                digit(byte[0]) * 16 + digit(byte[1]),
                count,
            ));
        } else {
            assert_eq!(part.len() % 2, 0, "fixture hex must have complete bytes");
            result.extend(
                part.as_bytes()
                    .as_chunks::<2>()
                    .0
                    .iter()
                    .map(|pair| digit(pair[0]) * 16 + digit(pair[1])),
            );
        }
        assert!(result.len() <= 69_633, "bounded fixture expansion");
    }
    result
}

fn string(hex: &str) -> String {
    String::from_utf8(bytes(hex)).expect("expected strings must be UTF-8")
}

#[test]
fn shared_framing_contract() {
    let corpus = include_str!("../../protocol/fixtures/framing.tsv");
    let mut exercised = 0;
    for line in corpus.lines().filter(|line| !line.starts_with('#')) {
        let columns: Vec<_> = line.split('\t').collect();
        assert_eq!(columns.len(), 8, "fixture must have eight columns");
        let name = columns[0];
        let input = bytes(columns[2]);
        if columns[1] != "ok" {
            let error = wire::decode(&input).expect_err(name);
            assert_eq!(error.code(), columns[1], "{name}");
        } else {
            assert!(input.is_ascii(), "{name}: every published byte is ASCII");
            let records = if columns[7] == "-" {
                Vec::new()
            } else {
                columns[7]
                    .split(';')
                    .map(|record| record.split(',').map(string).collect())
                    .collect()
            };
            let expected = Frame {
                attachment: string(columns[3]),
                generation: columns[4].parse().expect("fixture generation"),
                first_sequence: columns[5].parse().expect("fixture first sequence"),
                records,
            };
            assert_eq!(wire::decode(&input).expect(name), expected, "{name}");
            assert_eq!(
                expected.last_sequence().expect(name),
                columns[6].parse::<u32>().expect("fixture last sequence"),
                "{name}"
            );
            assert_eq!(wire::encode(&expected).expect(name), input, "{name}");
        }
        exercised += 1;
    }
    assert_eq!(exercised, 43);
}
