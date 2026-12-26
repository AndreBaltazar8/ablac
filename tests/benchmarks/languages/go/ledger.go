package main

import (
	"bytes"
	"encoding/csv"
	"encoding/json"
	"io"
	"math"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"
)

func check(e error) {
	if e != nil {
		panic(e)
	}
}

func save(path string, b []byte) {
	tmp, e := os.CreateTemp(filepath.Dir(path), ".ledger-*")
	check(e)
	_, e = tmp.Write(b)
	check(e)
	check(tmp.Sync())
	check(tmp.Close())
	check(os.Rename(tmp.Name(), path))
}

type Account struct{ Account, Team string }

type Item struct {
	Month string `json:"month"`
	Team  string `json:"team"`
	Cents int64  `json:"cents"`
}

func main() {
	a := os.Args
	data, e := os.ReadFile(a[2])
	check(e)
	var rows []Account
	check(json.Unmarshal(data, &rows))
	names := map[string]string{}
	for _, r := range rows {
		if r.Account == "" || r.Team == "" || names[r.Account] != "" {
			panic("account")
		}
		names[r.Account] = r.Team
	}
	f, e := os.Open(a[1])
	check(e)
	defer f.Close()
	r := csv.NewReader(f)
	h, e := r.Read()
	check(e)
	idx := map[string]int{}
	for i, k := range h {
		if _, exists := idx[k]; exists {
			panic("duplicate header")
		}
		idx[k] = i
	}
	for _, name := range []string{"date", "account", "amount"} {
		if _, ok := idx[name]; !ok {
			panic("missing header")
		}
	}
	day, id, amount := idx["date"], idx["account"], idx["amount"]
	totals := map[string]int64{}
	for {
		row, e := r.Read()
		if e == io.EOF {
			break
		}
		check(e)
		team := names[row[id]]
		if team == "" {
			panic("unknown account")
		}
		t, e := time.Parse("2006-01-02", row[day])
		check(e)
		key := t.Format("2006-01") + team
		price := row[amount]
		dot := len(price) - 3
		if dot < 1 || price[dot] != '.' || strings.HasPrefix(price, "+") || price[:dot] == "-" {
			panic("price")
		}
		v, e := strconv.ParseInt(price[:dot]+price[dot+1:], 10, 64)
		check(e)
		old := totals[key]
		if (v > 0 && old > math.MaxInt64-v) || (v < 0 && old < math.MinInt64-v) {
			panic("overflow")
		}
		totals[key] = old + v
	}
	keys := []string{}
	for k := range totals {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	items := []Item{}
	var out, j bytes.Buffer
	w := csv.NewWriter(&out)
	check(w.Write([]string{"month", "team", "cents"}))
	for _, k := range keys {
		v := totals[k]
		items = append(items, Item{k[:7], k[7:], v})
		check(w.Write([]string{k[:7], k[7:], strconv.FormatInt(v, 10)}))
	}
	w.Flush()
	check(w.Error())
	enc := json.NewEncoder(&j)
	enc.SetEscapeHTML(false)
	check(enc.Encode(items))
	save(a[3]+".json", j.Bytes())
	save(a[3]+".csv", out.Bytes())
}
