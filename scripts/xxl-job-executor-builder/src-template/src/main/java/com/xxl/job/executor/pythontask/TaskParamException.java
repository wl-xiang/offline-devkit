package com.xxl.job.executor.pythontask;

/**
 * Raised when a job parameter cannot be parsed or violates safety constraints.
 */
public class TaskParamException extends Exception {

    public TaskParamException(String message) {
        super(message);
    }

    public TaskParamException(String message, Throwable cause) {
        super(message, cause);
    }
}
