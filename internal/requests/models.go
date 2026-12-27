package requests

import "encoding/json"

const (
	StatusPending   = "pending"
	StatusCompleted = "completed"
	StatusFailed    = "failed"
)

type queuedRequest struct {
	ID     string
	Status string
	Result json.RawMessage
	Err    error
}

type PollResponse struct {
	RequestID string          `json:"request_id"`
	Status    string          `json:"status"`
	Result    json.RawMessage `json:"result,omitempty"`
}
